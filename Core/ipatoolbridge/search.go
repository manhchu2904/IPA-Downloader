package ipatoolbridge

import (
	"encoding/json"
	"fmt"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"

	"github.com/majd/ipatool/v2/pkg/appstore"
)

// AppDTO represents an App Store application for Swift.
type AppDTO struct {
	ID               int64    `json:"id"`
	BundleID         string   `json:"bundleId"`
	Name             string   `json:"name"`
	Version          string   `json:"version"`
	Price            float64  `json:"price"`
	ArtworkURL       string   `json:"artworkUrl,omitempty"`
	SellerName       string   `json:"sellerName,omitempty"`
	Platforms        []string `json:"platforms,omitempty"`
	FileSizeBytes    int64    `json:"fileSizeBytes,omitempty"`
	MinimumOSVersion string   `json:"minimumOsVersion,omitempty"`
	PurchaseDate     string   `json:"purchaseDate,omitempty"`
	IsDelisted       bool     `json:"isDelisted,omitempty"`
}

var catalogHTTPClient = &http.Client{Timeout: 8 * time.Second}

func parseFlexibleInt64(raw json.RawMessage) int64 {
	trimmed := strings.TrimSpace(string(raw))
	trimmed = strings.Trim(trimmed, `"`)
	if trimmed == "" || trimmed == "null" {
		return 0
	}
	v, err := strconv.ParseInt(trimmed, 10, 64)
	if err != nil {
		return 0
	}
	return v
}

func enrichAppDTOsWithArtwork(apps []AppDTO, markDelisted bool) {
	if len(apps) == 0 {
		return
	}

	type lookupMeta struct {
		artwork          string
		seller           string
		fileSizeBytes    int64
		minimumOSVersion string
		version          string
		price            float64
		bundleID         string
		name             string
	}

	const batchSize = 150
	for start := 0; start < len(apps); start += batchSize {
		end := start + batchSize
		if end > len(apps) {
			end = len(apps)
		}

		seen := make(map[string]struct{}, end-start)
		ids := make([]string, 0, end-start)
		for i := start; i < end; i++ {
			if apps[i].ID > 0 {
				idStr := strconv.FormatInt(apps[i].ID, 10)
				if _, exists := seen[idStr]; !exists {
					seen[idStr] = struct{}{}
					ids = append(ids, idStr)
				}
			}
		}
		if len(ids) == 0 {
			continue
		}

		params := url.Values{}
		params.Set("id", strings.Join(ids, ","))
		req, err := http.NewRequest(http.MethodGet, "https://itunes.apple.com/lookup?"+params.Encode(), nil)
		if err != nil {
			continue
		}
		resp, err := catalogHTTPClient.Do(req)
		if err != nil {
			continue
		}

		var payload struct {
			Results []struct {
				TrackID          int64           `json:"trackId"`
				BundleID         string          `json:"bundleId"`
				TrackName        string          `json:"trackName"`
				Version          string          `json:"version"`
				Price            float64         `json:"price"`
				ArtworkURL100    string          `json:"artworkUrl100"`
				ArtworkURL512    string          `json:"artworkUrl512"`
				ArtworkURL60     string          `json:"artworkUrl60"`
				ArtistName       string          `json:"artistName"`
				SellerName       string          `json:"sellerName"`
				FileSizeBytes    json.RawMessage `json:"fileSizeBytes"`
				MinimumOSVersion string          `json:"minimumOsVersion"`
			} `json:"results"`
		}

		batchOK := resp.StatusCode == http.StatusOK
		if batchOK {
			if decErr := json.NewDecoder(resp.Body).Decode(&payload); decErr != nil {
				batchOK = false
			}
		}
		resp.Body.Close()
		if !batchOK {
			continue
		}

		byID := make(map[int64]lookupMeta, len(payload.Results))
		for _, item := range payload.Results {
			art := item.ArtworkURL100
			if art == "" {
				art = item.ArtworkURL512
			}
			if art == "" {
				art = item.ArtworkURL60
			}
			seller := item.ArtistName
			if seller == "" {
				seller = item.SellerName
			}
			byID[item.TrackID] = lookupMeta{
				artwork:          art,
				seller:           seller,
				fileSizeBytes:    parseFlexibleInt64(item.FileSizeBytes),
				minimumOSVersion: strings.TrimSpace(item.MinimumOSVersion),
				version:          strings.TrimSpace(item.Version),
				price:            item.Price,
				bundleID:         strings.TrimSpace(item.BundleID),
				name:             strings.TrimSpace(item.TrackName),
			}
		}

		for i := start; i < end; i++ {
			if meta, ok := byID[apps[i].ID]; ok {
				apps[i].ArtworkURL = meta.artwork
				apps[i].SellerName = meta.seller
				if meta.fileSizeBytes > 0 {
					apps[i].FileSizeBytes = meta.fileSizeBytes
				}
				if meta.minimumOSVersion != "" {
					apps[i].MinimumOSVersion = meta.minimumOSVersion
				}
				if apps[i].Version == "" && meta.version != "" {
					apps[i].Version = meta.version
				}
				if apps[i].BundleID == "" && meta.bundleID != "" {
					apps[i].BundleID = meta.bundleID
				}
				if apps[i].Name == "" && meta.name != "" {
					apps[i].Name = meta.name
				}
				if apps[i].Price == 0 && meta.price > 0 {
					apps[i].Price = meta.price
				}
			} else if markDelisted && apps[i].ID > 0 {
				apps[i].IsDelisted = true
			}
		}
	}
}

func toAppDTO(a appstore.App) AppDTO {
	platforms := make([]string, 0, len(a.Platforms))
	for _, p := range a.Platforms {
		platforms = append(platforms, string(p))
	}
	var purchaseDate string
	if !a.PurchaseDate.IsZero() {
		purchaseDate = a.PurchaseDate.UTC().Format(time.RFC3339)
	}
	return AppDTO{
		ID:           a.ID,
		BundleID:     a.BundleID,
		Name:         a.Name,
		Version:      a.Version,
		Price:        a.Price,
		Platforms:    platforms,
		PurchaseDate: purchaseDate,
	}
}

func parsePlatformOrDefault(raw string) (appstore.Platform, error) {
	if strings.TrimSpace(raw) == "" {
		return appstore.PlatformIPhone, nil
	}
	return appstore.ParsePlatform(raw)
}

// Search searches the App Store using the given account and optional storefront override
// (e.g. "143441" for US, "143471" for VN). Pass "" to use the account's default storefront.
func (c *Client) Search(accountID, term, storefrontOverride, platformName string, limit int) (string, error) {
	st, acc, err := c.loadAccount(accountID)
	if err != nil {
		return "", err
	}
	if strings.TrimSpace(storefrontOverride) != "" {
		acc.StoreFront = strings.TrimSpace(storefrontOverride)
	}

	platform, err := parsePlatformOrDefault(platformName)
	if err != nil {
		return "", err
	}
	if limit <= 0 {
		limit = 20
	}

	out, err := st.Search(appstore.SearchInput{
		Account:  acc,
		Term:     strings.TrimSpace(term),
		Limit:    int64(limit),
		Platform: platform,
	})
	if err != nil {
		return "", fmt.Errorf("search failed: %w", err)
	}

	results := make([]AppDTO, 0, len(out.Results))
	for _, a := range out.Results {
		results = append(results, toAppDTO(a))
	}
	enrichAppDTOsWithArtwork(results, false)

	b, err := json.Marshal(results)
	return string(b), err
}

// Lookup fetches a single app by bundleID or numeric appID.
func (c *Client) Lookup(accountID, bundleID string, appID int64, storefrontOverride, platformName string) (string, error) {
	st, acc, err := c.loadAccount(accountID)
	if err != nil {
		return "", err
	}
	if strings.TrimSpace(storefrontOverride) != "" {
		acc.StoreFront = strings.TrimSpace(storefrontOverride)
	}

	platform, err := parsePlatformOrDefault(platformName)
	if err != nil {
		return "", err
	}

	out, err := st.Lookup(appstore.LookupInput{
		Account:  acc,
		AppID:    appID,
		BundleID: strings.TrimSpace(bundleID),
		Platform: platform,
	})
	if err != nil {
		return "", fmt.Errorf("lookup failed: %w", err)
	}

	items := []AppDTO{toAppDTO(out.App)}
	enrichAppDTOsWithArtwork(items, false)
	b, err := json.Marshal(items[0])
	return string(b), err
}
