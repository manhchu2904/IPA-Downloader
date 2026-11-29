package ipatoolbridge

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/majd/ipatool/v2/pkg/appstore"
	"github.com/schollz/progressbar/v3"
)

// ProgressListener is implemented in Swift to receive live download progress updates.
type ProgressListener interface {
	OnProgress(downloadID string, downloadedBytes int64, totalBytes int64, percent float64, stage string)
}

// DownloadResultDTO is returned by Download as JSON.
type DownloadResultDTO struct {
	FilePath string `json:"filePath"`
	FileName string `json:"fileName"`
	FileSize int64  `json:"fileSize"`
}

// Download acquires a free license if needed, downloads the .ipa for the given app
// (and optional externalVersionID), replicates SINF, and saves it into outputDir.
func (c *Client) Download(
	downloadID string,
	accountID string,
	appID int64,
	bundleID string,
	appName string,
	price float64,
	externalVersionID string,
	platformName string,
	outputDir string,
	purchaseIfNeeded bool,
	listener ProgressListener,
) (string, error) {
	st, acc, err := c.loadAccount(accountID)
	if err != nil {
		return "", err
	}

	platform, err := parsePlatformOrDefault(platformName)
	if err != nil {
		return "", err
	}

	if err := os.MkdirAll(outputDir, 0o755); err != nil {
		return "", fmt.Errorf("create output dir: %w", err)
	}

	ctx, cancel := context.WithCancel(context.Background())
	c.mu.Lock()
	if c.pausedDownloads[downloadID] {
		delete(c.pausedDownloads, downloadID)
		c.mu.Unlock()
		cancel()
		return "", errors.New("download_paused")
	}
	c.activeCancels[downloadID] = cancel
	c.mu.Unlock()

	defer func() {
		cancel()
		c.mu.Lock()
		delete(c.activeCancels, downloadID)
		delete(c.pausedDownloads, downloadID)
		c.mu.Unlock()
	}()

	fileKey := fmt.Sprintf("%s|%s|%d", outputDir, strings.TrimSpace(bundleID), appID)
	for {
		c.mu.Lock()
		prevDone := c.activeFileDone[fileKey]
		if prevDone == nil {
			doneCh := make(chan struct{})
			c.activeFileDone[fileKey] = doneCh
			c.mu.Unlock()
			defer func() {
				c.mu.Lock()
				if c.activeFileDone[fileKey] == doneCh {
					delete(c.activeFileDone, fileKey)
				}
				c.mu.Unlock()
				close(doneCh)
			}()
			break
		}
		c.mu.Unlock()

		select {
		case <-prevDone:
		case <-ctx.Done():
			c.mu.Lock()
			wasPaused := c.pausedDownloads[downloadID]
			delete(c.pausedDownloads, downloadID)
			c.mu.Unlock()
			if wasPaused {
				return "", errors.New("download_paused")
			}
			return "", errors.New("download_canceled")
		}
	}

	app := appstore.App{
		ID:       appID,
		BundleID: bundleID,
		Name:     appName,
		Price:    price,
	}

	notify := func(downloaded, total int64, pct float64, stage string) {
		if listener != nil {
			listener.OnProgress(downloadID, downloaded, total, pct, stage)
		}
	}

	initialPartialBytes := c.GetPartialDownloadBytes(outputDir, bundleID, appID)
	if initialPartialBytes > 0 {
		notify(initialPartialBytes, 0, 0, "downloading")
	} else {
		notify(0, 0, 0, "preparing")
	}

	resolvedExtVersionID := strings.TrimSpace(externalVersionID)
	if resolvedExtVersionID == "" && appID > 0 {
		if fastID := resolveFastLatestExternalVersionID(ctx, appID, acc.StoreFront, platform); fastID != "" {
			resolvedExtVersionID = fastID
		}
	}

	bar := progressbar.NewOptions64(
		-1,
		progressbar.OptionSetWriter(io.Discard),
		progressbar.OptionThrottle(150*time.Millisecond),
	)

	stopProgress := make(chan struct{})
	var stopOnce sync.Once
	var progressWG sync.WaitGroup
	stopTicker := func() {
		stopOnce.Do(func() {
			close(stopProgress)
			progressWG.Wait()
		})
	}
	defer stopTicker()

	var lastTotal int64

	progressWG.Add(1)
	go func() {
		defer progressWG.Done()
		ticker := time.NewTicker(250 * time.Millisecond)
		defer ticker.Stop()
		var lastReportedBytes int64 = -1
		var lastReportedMax int64 = -1
		var notifiedPatching bool
		for {
			select {
			case <-stopProgress:
				return
			case <-ticker.C:
				state := bar.State()
				curBytes := int64(state.CurrentBytes)
				if state.Max <= 0 && curBytes <= 0 {
					continue
				}
				if state.Max > 0 {
					atomic.StoreInt64(&lastTotal, state.Max)
					if curBytes >= state.Max {
						if !notifiedPatching {
							notifiedPatching = true
							notify(curBytes, state.Max, 0.99, "patching_sinf")
						}
						continue
					}
				}
				if curBytes == lastReportedBytes && state.Max == lastReportedMax {
					continue
				}
				lastReportedBytes = curBytes
				lastReportedMax = state.Max
				notify(curBytes, state.Max, state.CurrentPercent, "downloading")
			}
		}
	}()

	runDownload := func() (appstore.DownloadOutput, error) {
		return st.Download(appstore.DownloadInput{
			Context:           ctx,
			Account:           acc,
			App:               app,
			OutputPath:        outputDir,
			Progress:          bar,
			ExternalVersionID: resolvedExtVersionID,
			Platform:          platform,
		})
	}

	out, err := runDownload()
	if errors.Is(err, appstore.ErrPasswordTokenExpired) {
		if refreshed, rErr := c.refreshAccountToken(st, acc); rErr == nil {
			acc = refreshed
			out, err = runDownload()
		}
	}
	if err != nil && ctx.Err() == nil && errors.Is(err, appstore.ErrLicenseRequired) && purchaseIfNeeded && price == 0 {
		notify(0, 0, 0, "acquiring_license")
		updatedAcc, pErr := c.acquireFreeLicense(st, acc, app, platform)
		if pErr != nil {
			stopTicker()
			return "", fmt.Errorf("failed to acquire free license: %w", pErr)
		}
		acc = updatedAcc
		out, err = runDownload()
	}

	stopTicker()

	handleCancelOrPause := func(origErr error) (string, error) {
		c.mu.Lock()
		wasPaused := c.pausedDownloads[downloadID]
		delete(c.pausedDownloads, downloadID)
		c.mu.Unlock()

		if wasPaused {
			persisted := c.GetPartialDownloadBytes(outputDir, bundleID, appID)
			total := atomic.LoadInt64(&lastTotal)
			pct := 0.0
			if total > 0 && persisted > 0 {
				pct = float64(persisted) / float64(total)
				if pct > 1 {
					pct = 1
				}
			}
			notify(persisted, total, pct, "paused")
			return "", errors.New("download_paused")
		}
		if errors.Is(ctx.Err(), context.Canceled) {
			return "", errors.New("download_canceled")
		}
		return "", fmt.Errorf("download failed: %w", origErr)
	}

	if err != nil {
		return handleCancelOrPause(err)
	}

	if ctxErr := ctx.Err(); ctxErr != nil {
		return handleCancelOrPause(ctxErr)
	}

	if len(out.Sinfs) > 0 {
		notify(0, 0, 0.98, "patching_sinf")
		if err := st.ReplicateSinf(appstore.ReplicateSinfInput{
			Sinfs:       out.Sinfs,
			PackagePath: out.DestinationPath,
		}); err != nil {
			return "", fmt.Errorf("replicate sinf failed: %w", err)
		}
	}

	var size int64
	if fi, statErr := os.Stat(out.DestinationPath); statErr == nil {
		size = fi.Size()
	}

	notify(size, size, 1.0, "completed")

	res := DownloadResultDTO{
		FilePath: out.DestinationPath,
		FileName: filepath.Base(out.DestinationPath),
		FileSize: size,
	}
	b, err := json.Marshal(res)
	return string(b), err
}

// PauseDownload pauses an active download while preserving partial .tmp data for HTTP Range resume.
func (c *Client) PauseDownload(downloadID string) {
	c.mu.Lock()
	c.pausedDownloads[downloadID] = true
	cancel, ok := c.activeCancels[downloadID]
	c.mu.Unlock()
	if ok {
		cancel()
	}
}

// CancelDownload cancels an in-flight download by its downloadID.
func (c *Client) CancelDownload(downloadID string) {
	c.mu.Lock()
	delete(c.pausedDownloads, downloadID)
	cancel, ok := c.activeCancels[downloadID]
	delete(c.activeCancels, downloadID)
	c.mu.Unlock()
	if ok {
		cancel()
	}
}

func partialPrefix(bundleID string, appID int64) string {
	b := strings.TrimSpace(bundleID)
	switch {
	case b != "" && appID != 0:
		return fmt.Sprintf("%s_%d_", b, appID)
	case b != "":
		return b + "_"
	case appID != 0:
		return fmt.Sprintf("%d_", appID)
	default:
		return ""
	}
}

func findPartialTmpFile(outputDir, bundleID string, appID int64) (string, int64) {
	prefix := partialPrefix(bundleID, appID)
	if prefix == "" || strings.TrimSpace(outputDir) == "" {
		return "", 0
	}
	entries, err := os.ReadDir(outputDir)
	if err != nil {
		return "", 0
	}
	var bestPath string
	var bestSize int64
	var bestMod time.Time
	for _, entry := range entries {
		if entry.IsDir() {
			continue
		}
		name := entry.Name()
		if !strings.HasPrefix(name, prefix) {
			continue
		}
		if !strings.HasSuffix(name, ".ipa.tmp") && !strings.HasSuffix(name, ".pkg.tmp") {
			continue
		}
		info, err := entry.Info()
		if err != nil {
			continue
		}
		if bestPath == "" || info.ModTime().After(bestMod) {
			bestPath = filepath.Join(outputDir, name)
			bestSize = info.Size()
			bestMod = info.ModTime()
		}
	}
	return bestPath, bestSize
}

// GetPartialDownloadBytes returns the contiguous byte length saved in the .tmp file on disk.
func (c *Client) GetPartialDownloadBytes(outputDir, bundleID string, appID int64) int64 {
	_, size := findPartialTmpFile(outputDir, bundleID, appID)
	return size
}

// CleanupPartialDownload removes partial .tmp and .tmp.ipatool-parts entries for a canceled download.
func (c *Client) CleanupPartialDownload(outputDir, bundleID string, appID int64) {
	prefix := partialPrefix(bundleID, appID)
	if prefix == "" || strings.TrimSpace(outputDir) == "" {
		return
	}
	entries, err := os.ReadDir(outputDir)
	if err != nil {
		return
	}
	for _, entry := range entries {
		name := entry.Name()
		if !strings.HasPrefix(name, prefix) {
			continue
		}
		if strings.HasSuffix(name, ".tmp") || strings.HasSuffix(name, ".tmp.ipatool-parts") {
			_ = os.RemoveAll(filepath.Join(outputDir, name))
		}
	}
}

var fastVersionHTTPClient = &http.Client{Timeout: 2500 * time.Millisecond}

var fastVersionCache sync.Map

var storefrontCountryMap = map[string]string{
	"143441": "us",
	"143442": "fr",
	"143443": "de",
	"143444": "gb",
	"143445": "nl",
	"143446": "be",
	"143447": "dk",
	"143448": "fi",
	"143449": "no",
	"143450": "se",
	"143451": "ch",
	"143452": "at",
	"143453": "it",
	"143454": "es",
	"143455": "ca",
	"143456": "pt",
	"143457": "ie",
	"143458": "nz",
	"143460": "au",
	"143461": "in",
	"143462": "jp",
	"143463": "hk",
	"143464": "sg",
	"143465": "cn",
	"143466": "kr",
	"143467": "th",
	"143468": "id",
	"143469": "ru",
	"143470": "tw",
	"143471": "vn",
	"143473": "my",
	"143474": "ph",
	"143479": "tr",
	"143503": "br",
}

func storefrontToCountryCode(storeFront string) string {
	id, _, _ := strings.Cut(strings.TrimSpace(storeFront), ",")
	id, _, _ = strings.Cut(id, "-")
	if cc, ok := storefrontCountryMap[id]; ok {
		return cc
	}
	return "us"
}

func resolveFastLatestExternalVersionID(ctx context.Context, appID int64, storeFront string, platform appstore.Platform) string {
	if appID <= 0 || platform == appstore.PlatformMacOS || platform == appstore.PlatformVisionOS {
		return ""
	}
	cc := storefrontToCountryCode(storeFront)
	appIDStr := strconv.FormatInt(appID, 10)
	cacheKey := fmt.Sprintf("%s|%s|%s", appIDStr, cc, platform)
	if cached, ok := fastVersionCache.Load(cacheKey); ok {
		if s, ok := cached.(string); ok && s != "" {
			return s
		}
	}
	catalogs := []string{"enterprisestore", "iphone", "ipad"}
	if platform == appstore.PlatformIPad {
		catalogs = []string{"ipad", "enterprisestore", "iphone"}
	}

	reqCtx, cancel := context.WithTimeout(ctx, 2500*time.Millisecond)
	defer cancel()

	for _, catalog := range catalogs {
		params := url.Values{}
		params.Set("version", "2")
		params.Set("id", appIDStr)
		params.Set("p", "mdm-lockup")
		params.Set("caller", "MDM")
		params.Set("platform", catalog)
		params.Set("cc", cc)
		params.Set("l", "en")

		endpoint := "https://uclient-api.itunes.apple.com/WebObjects/MZStorePlatform.woa/wa/lookup?" + params.Encode()
		req, err := http.NewRequestWithContext(reqCtx, http.MethodGet, endpoint, nil)
		if err != nil {
			continue
		}
		req.Header.Set("User-Agent", "Configurator/2.15 (Macintosh; OS X 11.0.0; 16G29) AppleWebKit/2603.3.8")
		resp, err := fastVersionHTTPClient.Do(req)
		if err != nil {
			continue
		}

		var payload struct {
			Results map[string]struct {
				Offers []struct {
					BuyParams string `json:"buyParams"`
					Version   struct {
						ExternalID json.RawMessage `json:"externalId"`
					} `json:"version"`
				} `json:"offers"`
			} `json:"results"`
		}
		ok := resp.StatusCode == http.StatusOK && json.NewDecoder(resp.Body).Decode(&payload) == nil
		resp.Body.Close()
		if !ok {
			continue
		}
		item, exists := payload.Results[appIDStr]
		if !exists || len(item.Offers) == 0 {
			continue
		}
		rawID := strings.TrimSpace(strings.Trim(string(item.Offers[0].Version.ExternalID), `"`))
		if rawID != "" && rawID != "null" {
			fastVersionCache.Store(cacheKey, rawID)
			return rawID
		}
		if item.Offers[0].BuyParams != "" {
			if vals, qErr := url.ParseQuery(item.Offers[0].BuyParams); qErr == nil {
				if v := strings.TrimSpace(vals.Get("appExtVrsId")); v != "" {
					fastVersionCache.Store(cacheKey, v)
					return v
				}
			}
		}
	}

	// Secondary fast fallback using the public version directory.
	histReq, err := http.NewRequestWithContext(reqCtx, http.MethodGet, "https://apis.bilin.eu.org/history/"+appIDStr, nil)
	if err != nil {
		return ""
	}
	histReq.Header.Set("User-Agent", "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X)")
	histResp, err := fastVersionHTTPClient.Do(histReq)
	if err != nil {
		return ""
	}
	defer histResp.Body.Close()
	if histResp.StatusCode != http.StatusOK {
		return ""
	}
	var histPayload struct {
		Data []struct {
			ExternalIdentifier json.RawMessage `json:"external_identifier"`
		} `json:"data"`
	}
	if json.NewDecoder(histResp.Body).Decode(&histPayload) != nil {
		return ""
	}
	for _, entry := range histPayload.Data {
		rawID := strings.TrimSpace(strings.Trim(string(entry.ExternalIdentifier), `"`))
		if rawID != "" && rawID != "null" {
			fastVersionCache.Store(cacheKey, rawID)
			return rawID
		}
	}
	return ""
}
