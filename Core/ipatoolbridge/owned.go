package ipatoolbridge

import (
	"encoding/json"
	"errors"
	"fmt"
	"strings"

	"github.com/majd/ipatool/v2/pkg/appstore"
)

// OwnedAppsPageDTO is returned by ListOwnedApps as JSON.
type OwnedAppsPageDTO struct {
	Count      int      `json:"count"`
	TotalCount int      `json:"totalCount"`
	Page       int      `json:"page"`
	HasMore    bool     `json:"hasMore"`
	Results    []AppDTO `json:"results"`
}

// ListOwnedApps lists apps purchased/acquired by the given Apple ID using majd/ipatool's OwnedApps API
// and enriches them with App Store artwork, file size, minimum OS version, and delisted status.
func (c *Client) ListOwnedApps(accountID string, page, limit int, platformName string) (string, error) {
	st, acc, err := c.loadAccount(accountID)
	if err != nil {
		return "", err
	}

	var platform appstore.Platform
	if strings.TrimSpace(platformName) != "" {
		platform, err = appstore.ParsePlatform(platformName)
		if err != nil {
			return "", err
		}
	}

	if page < 1 {
		page = 1
	}
	if limit <= 0 {
		limit = appstore.MaxOwnedAppsLimit
	}
	if limit > appstore.MaxOwnedAppsLimit {
		limit = appstore.MaxOwnedAppsLimit
	}

	out, err := st.OwnedApps(appstore.OwnedAppsInput{
		Account:  acc,
		Page:     page,
		Limit:    limit,
		Platform: platform,
	})
	if errors.Is(err, appstore.ErrPasswordTokenExpired) {
		if refreshed, rErr := c.refreshAccountToken(st, acc); rErr == nil {
			acc = refreshed
			out, err = st.OwnedApps(appstore.OwnedAppsInput{
				Account:  acc,
				Page:     page,
				Limit:    limit,
				Platform: platform,
			})
		}
	}
	if err != nil {
		return "", fmt.Errorf("list owned apps failed: %w", err)
	}

	results := make([]AppDTO, 0, len(out.Results))
	for _, a := range out.Results {
		results = append(results, toAppDTO(a))
	}
	enrichAppDTOsWithArtwork(results, true)

	dto := OwnedAppsPageDTO{
		Count:      len(results),
		TotalCount: out.TotalCount,
		Page:       out.Page,
		HasMore:    out.Page*limit < out.TotalCount && len(results) > 0,
		Results:    results,
	}
	b, err := json.Marshal(dto)
	return string(b), err
}
