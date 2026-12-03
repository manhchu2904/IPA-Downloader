package ipatoolbridge

import (
	"bytes"
	"crypto/aes"
	"crypto/cipher"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
)

var (
	vaultMagicHeader      = []byte("IPADLENC1")
	errVaultDecryptFailed = errors.New("vault_decrypt_failed")
)

const vaultMasterKeyLen = 32

func parseMasterKeyHex(hexKey string) ([]byte, error) {
	trimmed := strings.TrimSpace(hexKey)
	if trimmed == "" {
		return nil, nil
	}
	decoded, err := hex.DecodeString(trimmed)
	if err != nil {
		return nil, fmt.Errorf("invalid vault key hex: %w", err)
	}
	if len(decoded) != vaultMasterKeyLen {
		return nil, fmt.Errorf("invalid vault key length: got %d, want %d", len(decoded), vaultMasterKeyLen)
	}
	return decoded, nil
}

func isVaultEncrypted(data []byte) bool {
	return bytes.HasPrefix(data, vaultMagicHeader)
}

func encryptVaultBytes(key, plaintext []byte) ([]byte, error) {
	if len(key) != vaultMasterKeyLen {
		return nil, errors.New("invalid encryption key length")
	}
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, fmt.Errorf("aes cipher: %w", err)
	}
	gcm, err := cipher.NewGCM(block)
	if err != nil {
		return nil, fmt.Errorf("gcm: %w", err)
	}
	nonce := make([]byte, gcm.NonceSize())
	if _, err := io.ReadFull(rand.Reader, nonce); err != nil {
		return nil, fmt.Errorf("nonce: %w", err)
	}
	sealed := gcm.Seal(nil, nonce, plaintext, vaultMagicHeader)
	out := make([]byte, 0, len(vaultMagicHeader)+len(nonce)+len(sealed))
	out = append(out, vaultMagicHeader...)
	out = append(out, nonce...)
	out = append(out, sealed...)
	return out, nil
}

func decryptVaultBytes(key, blob []byte) ([]byte, error) {
	if !isVaultEncrypted(blob) {
		return nil, errors.New("missing vault header")
	}
	if len(key) != vaultMasterKeyLen {
		return nil, errVaultDecryptFailed
	}
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, errVaultDecryptFailed
	}
	gcm, err := cipher.NewGCM(block)
	if err != nil {
		return nil, errVaultDecryptFailed
	}
	headerLen := len(vaultMagicHeader)
	nonceSize := gcm.NonceSize()
	if len(blob) <= headerLen+nonceSize {
		return nil, errVaultDecryptFailed
	}
	nonce := blob[headerLen : headerLen+nonceSize]
	ciphertext := blob[headerLen+nonceSize:]
	plain, err := gcm.Open(nil, nonce, ciphertext, vaultMagicHeader)
	if err != nil {
		return nil, errVaultDecryptFailed
	}
	return plain, nil
}

func loadEncryptedOrPlainFile(path string, key []byte) ([]byte, bool, error) {
	raw, err := os.ReadFile(path)
	if err != nil {
		return nil, false, err
	}
	if len(raw) == 0 {
		return nil, false, nil
	}
	if isVaultEncrypted(raw) {
		plain, decErr := decryptVaultBytes(key, raw)
		if decErr != nil {
			return nil, false, decErr
		}
		return plain, false, nil
	}
	return raw, true, nil
}

func atomicWritePrivateFile(path string, data []byte) error {
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return err
	}
	tmpPath := path + ".tmp"
	if err := os.WriteFile(tmpPath, data, 0o600); err != nil {
		return err
	}
	if err := os.Chmod(tmpPath, 0o600); err != nil {
		_ = os.Remove(tmpPath)
		return err
	}
	return os.Rename(tmpPath, path)
}
