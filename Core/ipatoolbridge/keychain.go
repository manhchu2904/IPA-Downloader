package ipatoolbridge

import (
	"encoding/json"
	"errors"
	"os"
	"sync"

	"github.com/majd/ipatool/v2/pkg/keychain"
)

// fileKeychain is a sandbox-safe, per-account keychain implementation backed
// by an AES-256-GCM encrypted JSON file inside the iOS app's Application Support directory.
// It implements github.com/majd/ipatool/v2/pkg/keychain.Keychain.
type fileKeychain struct {
	mu   sync.Mutex
	path string
	key  []byte
}

func newFileKeychain(path string, key []byte) keychain.Keychain {
	return &fileKeychain{
		path: path,
		key:  key,
	}
}

func (k *fileKeychain) load() (map[string][]byte, error) {
	data, wasPlaintext, err := loadEncryptedOrPlainFile(k.path, k.key)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return map[string][]byte{}, nil
		}
		return nil, err
	}
	if len(data) == 0 {
		return map[string][]byte{}, nil
	}
	var store map[string][]byte
	if err := json.Unmarshal(data, &store); err != nil {
		return map[string][]byte{}, nil
	}
	if store == nil {
		store = map[string][]byte{}
	}
	if wasPlaintext && len(k.key) == vaultMasterKeyLen && len(store) > 0 {
		_ = k.save(store)
	}
	return store, nil
}

func (k *fileKeychain) save(store map[string][]byte) error {
	data, err := json.MarshalIndent(store, "", "  ")
	if err != nil {
		return err
	}
	payload := data
	if len(k.key) == vaultMasterKeyLen {
		payload, err = encryptVaultBytes(k.key, data)
		if err != nil {
			return err
		}
	}
	return atomicWritePrivateFile(k.path, payload)
}

func (k *fileKeychain) Get(key string) ([]byte, error) {
	k.mu.Lock()
	defer k.mu.Unlock()

	store, err := k.load()
	if err != nil {
		return nil, err
	}
	val, ok := store[key]
	if !ok {
		return nil, os.ErrNotExist
	}
	out := make([]byte, len(val))
	copy(out, val)
	return out, nil
}

func (k *fileKeychain) Set(key string, data []byte) error {
	k.mu.Lock()
	defer k.mu.Unlock()

	store, err := k.load()
	if err != nil {
		return err
	}
	cp := make([]byte, len(data))
	copy(cp, data)
	store[key] = cp
	return k.save(store)
}

func (k *fileKeychain) Remove(key string) error {
	k.mu.Lock()
	defer k.mu.Unlock()

	store, err := k.load()
	if err != nil {
		return err
	}
	delete(store, key)
	return k.save(store)
}
