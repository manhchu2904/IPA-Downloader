package ipatoolbridge

import (
	"encoding/json"
	"errors"
	"net/http"
	"net/url"
	"os"
	"strings"
	"sync"
	"time"

	cookiejar "github.com/juju/persistent-cookiejar"
	apphttp "github.com/majd/ipatool/v2/pkg/http"
)

type persistedCookieEntry struct {
	Name          string    `json:"Name"`
	Value         string    `json:"Value"`
	Domain        string    `json:"Domain"`
	Path          string    `json:"Path"`
	Secure        bool      `json:"Secure"`
	HttpOnly      bool      `json:"HttpOnly"`
	Persistent    bool      `json:"Persistent"`
	HostOnly      bool      `json:"HostOnly"`
	Expires       time.Time `json:"Expires"`
	CanonicalHost string    `json:"CanonicalHost"`
}

// encryptedCookieJar wraps an in-memory juju/persistent-cookiejar and persists
// cookies.json encrypted with AES-256-GCM when a 32-byte vault key is configured.
type encryptedCookieJar struct {
	mu   sync.Mutex
	path string
	key  []byte
	jar  *cookiejar.Jar
}

var _ apphttp.CookieJar = (*encryptedCookieJar)(nil)

func newEncryptedCookieJar(path string, key []byte) (*encryptedCookieJar, error) {
	memJar, err := cookiejar.New(&cookiejar.Options{NoPersist: true})
	if err != nil {
		return nil, err
	}

	ej := &encryptedCookieJar{
		path: path,
		key:  key,
		jar:  memJar,
	}

	plain, wasPlaintext, err := loadEncryptedOrPlainFile(path, key)
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return nil, err
	}

	if len(plain) > 0 {
		var entries []persistedCookieEntry
		if jsonErr := json.Unmarshal(plain, &entries); jsonErr == nil {
			now := time.Now()
			for _, e := range entries {
				if !e.Expires.IsZero() && e.Expires.Before(now) {
					continue
				}
				host := strings.TrimPrefix(strings.TrimSpace(e.CanonicalHost), ".")
				if host == "" {
					host = strings.TrimPrefix(strings.TrimSpace(e.Domain), ".")
				}
				if host == "" {
					continue
				}
				scheme := "http"
				if e.Secure {
					scheme = "https"
				}
				cookiePath := e.Path
				if cookiePath == "" {
					cookiePath = "/"
				}
				u := &url.URL{
					Scheme: scheme,
					Host:   host,
					Path:   cookiePath,
				}
				c := &http.Cookie{
					Name:     e.Name,
					Value:    e.Value,
					Path:     cookiePath,
					Expires:  e.Expires,
					Secure:   e.Secure,
					HttpOnly: e.HttpOnly,
				}
				if !e.HostOnly && strings.TrimSpace(e.Domain) != "" {
					c.Domain = e.Domain
				}
				memJar.SetCookies(u, []*http.Cookie{c})
			}
		}
	}

	if wasPlaintext && len(key) == vaultMasterKeyLen {
		_ = ej.Save()
	}

	return ej, nil
}

func (j *encryptedCookieJar) SetCookies(u *url.URL, cookies []*http.Cookie) {
	j.jar.SetCookies(u, cookies)
}

func (j *encryptedCookieJar) Cookies(u *url.URL) []*http.Cookie {
	return j.jar.Cookies(u)
}

func (j *encryptedCookieJar) Save() error {
	j.mu.Lock()
	defer j.mu.Unlock()

	plain, err := j.jar.MarshalJSON()
	if err != nil {
		return err
	}
	payload := plain
	if len(j.key) == vaultMasterKeyLen {
		payload, err = encryptVaultBytes(j.key, plain)
		if err != nil {
			return err
		}
	}
	return atomicWritePrivateFile(j.path, payload)
}
