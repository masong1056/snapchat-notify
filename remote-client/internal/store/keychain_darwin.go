//go:build darwin

package store

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"
)

const (
	keychainService = "com.snapchat-notify.remote.device-key"
	securityTool    = "/usr/bin/security"
	securityTimeout = 20 * time.Second
	// KeyStoreEnv set to "file" keeps the key in the private key file instead of the Keychain (for headless
	// machines and tests). It is an explicit choice, never a fallback.
	KeyStoreEnv = "SNAPCHAT_NOTIFY_REMOTE_KEY_STORE"
)

// keychain keeps the seed as a generic password in the user's login keychain, through Apple's /usr/bin/security.
// Reading uses stdout only. Saving feeds its command to `security -i` on stdin, so the secret is never in a
// process argument list. The item is an ordinary login-keychain item: it is not synchronized to iCloud and stays on
// this Mac (a data-protection "this device only" class needs a signing entitlement that an ad-hoc signed app lacks).
type keychain struct {
	service, account string
}

// DefaultVault returns the Keychain vault for a store folder, or nil when the file backend was asked for.
// Each folder has its own item, so a test folder never touches the real key.
func DefaultVault(dir string) Vault {
	if os.Getenv(KeyStoreEnv) == "file" {
		return nil
	}
	return &keychain{service: keychainService, account: accountFor(dir)}
}

func accountFor(dir string) string {
	if abs, err := filepath.Abs(dir); err == nil {
		dir = abs
	}
	if resolved, err := filepath.EvalSymlinks(dir); err == nil {
		dir = resolved
	}
	sum := sha256.Sum256([]byte(filepath.Clean(dir)))
	return "device-key-" + hex.EncodeToString(sum[:8])
}

func (k *keychain) run(stdin string, args ...string) (string, error) {
	ctx, cancel := context.WithTimeout(context.Background(), securityTimeout)
	defer cancel()
	command := exec.CommandContext(ctx, securityTool, args...)
	if stdin != "" {
		command.Stdin = strings.NewReader(stdin)
	}
	var out, errOut bytes.Buffer
	command.Stdout, command.Stderr = &out, &errOut
	err := command.Run()
	if ctx.Err() != nil {
		return "", errors.New("the Keychain did not answer in time (it may be locked)")
	}
	if err != nil {
		var exit *exec.ExitError
		if errors.As(err, &exit) && exit.ExitCode() == 44 {
			return "", ErrVaultNotFound
		}
		return "", fmt.Errorf("the Keychain refused (%s)", oneLine(errOut.String(), err))
	}
	return out.String() + errOut.String(), nil
}

func oneLine(text string, fallback error) string {
	text = strings.Join(strings.Fields(text), " ")
	if text == "" {
		return fallback.Error()
	}
	if len(text) > 160 {
		text = text[:160]
	}
	return text
}

func (k *keychain) Get() ([]byte, error) {
	out, err := k.run("", "find-generic-password", "-s", k.service, "-a", k.account, "-w")
	if err != nil {
		return nil, err
	}
	seed, err := hex.DecodeString(strings.TrimSpace(out))
	if err != nil {
		return nil, errors.New("the saved Keychain item is not in the expected form")
	}
	return seed, nil
}

func (k *keychain) Set(seed []byte) error {
	secret := hex.EncodeToString(seed)
	line := fmt.Sprintf("add-generic-password -U -s %q -a %q -l %q -w %s\n",
		k.service, k.account, "Snapchat Notify Remote device key", secret)
	out, err := k.run(line, "-i")
	if err != nil {
		return strip(err, secret)
	}
	// Interactive mode reports a failed command on its output rather than by exit status.
	if lower := strings.ToLower(out); strings.Contains(lower, "error") || strings.Contains(lower, "security:") {
		return strip(errors.New("the Keychain refused ("+oneLine(out, errors.New("unknown"))+")"), secret)
	}
	return nil
}

func strip(err error, secret string) error {
	return errors.New(strings.ReplaceAll(err.Error(), secret, "[redacted]"))
}

func (k *keychain) Delete() error {
	_, err := k.run("", "delete-generic-password", "-s", k.service, "-a", k.account)
	return err
}
