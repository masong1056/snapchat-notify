//go:build !darwin

package store

// DefaultVault is nil here: outside macOS the key stays in the private device.key file.
func DefaultVault(dir string) Vault { return nil }
