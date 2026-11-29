#!/usr/bin/env bash
set -euo pipefail

# Builds:
#   1) iOS/Frameworks/libunicorn.a and/or iOS/Frameworks/libunicorn-sim.a
#      (Unicorn 2.1.4 patched for iOS / iOS Simulator arm64, required by majd/ipatool SAP signer)
#   2) iOS/Frameworks/Ipatoolbridge.xcframework (Go core bridge bound via gomobile)
#
# Usage:
#   ./scripts/build-xcframework.sh                          # Release build for iOS device (default)
#   ./scripts/build-xcframework.sh --debug                  # Debug build (keeps C & Go debug symbols)
#   ./scripts/build-xcframework.sh --target <ios|simulator|both>
#
# Must be run on macOS with Xcode Command Line Tools, Go 1.26+, cmake, and gomobile installed.

DEBUG_BUILD=0
TARGET_PLATFORM="ios"
while [ "$#" -gt 0 ]; do
  case "$1" in
    --debug|-d)
      DEBUG_BUILD=1
      shift
      ;;
    --target)
      if [ "$#" -lt 2 ]; then
        echo "Missing value for --target" >&2
        echo "Usage: $0 [--debug] [--target <ios|simulator|both>]" >&2
        exit 1
      fi
      TARGET_PLATFORM="$2"
      shift 2
      ;;
    --target=*)
      TARGET_PLATFORM="${1#--target=}"
      shift
      ;;
    *)
      echo "Unknown argument: $1" >&2
      echo "Usage: $0 [--debug] [--target <ios|simulator|both>]" >&2
      exit 1
      ;;
  esac
done

case "$TARGET_PLATFORM" in
  ios)
    BUILD_IOS=1
    BUILD_SIM=0
    GOMOBILE_TARGET="ios/arm64"
    ;;
  simulator)
    BUILD_IOS=0
    BUILD_SIM=1
    GOMOBILE_TARGET="iossimulator/arm64"
    ;;
  both)
    BUILD_IOS=1
    BUILD_SIM=1
    GOMOBILE_TARGET="ios/arm64,iossimulator/arm64"
    ;;
  *)
    echo "Invalid --target: $TARGET_PLATFORM (expected ios, simulator, or both)" >&2
    exit 1
    ;;
esac

if [ "$DEBUG_BUILD" -eq 1 ]; then
  CMAKE_BUILD_TYPE="Debug"
  GOMOBILE_LDFLAGS=""
  echo "==> Mode: DEBUG (keeping C & Go debug symbols), target: $TARGET_PLATFORM"
else
  CMAKE_BUILD_TYPE="Release"
  GOMOBILE_LDFLAGS="-s -w"
  echo "==> Mode: RELEASE, target: $TARGET_PLATFORM"
fi

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FRAMEWORKS_DIR="$ROOT_DIR/iOS/Frameworks"
mkdir -p "$FRAMEWORKS_DIR"

BUILD_DIR="$(mktemp -d /tmp/ipadl-build.XXXXXX)"
cleanup() {
  if [ -f "$ROOT_DIR/Core/go.mod" ]; then
    (cd "$ROOT_DIR/Core" && go mod edit -dropreplace github.com/majd/ipatool/v2 >/dev/null 2>&1) || true
  fi
  rm -rf "$BUILD_DIR"
}
trap cleanup EXIT

NEED_IOS_UNICORN=0
if [ "$BUILD_IOS" -eq 1 ]; then
  if [ "${USE_CACHED_UNICORN:-0}" = "1" ] && [ -s "$FRAMEWORKS_DIR/libunicorn.a" ]; then
    echo "==> [1/3] Using cached libunicorn.a ($FRAMEWORKS_DIR/libunicorn.a), skipping iOS device Unicorn build."
  else
    NEED_IOS_UNICORN=1
  fi
fi

NEED_SIM_UNICORN=0
if [ "$BUILD_SIM" -eq 1 ]; then
  if [ "${USE_CACHED_UNICORN:-0}" = "1" ] && [ -s "$FRAMEWORKS_DIR/libunicorn-sim.a" ]; then
    echo "==> [1/3] Using cached libunicorn-sim.a ($FRAMEWORKS_DIR/libunicorn-sim.a), skipping iOS Simulator Unicorn build."
  else
    NEED_SIM_UNICORN=1
  fi
fi

build_unicorn_lib() {
  local sdk_name="$1"
  local c_target="$2"
  local build_subdir="$3"
  local output_file="$4"
  local sdkroot
  sdkroot="$(xcrun --sdk "$sdk_name" --show-sdk-path)"

  echo "==> [1/3] Building patched Unicorn 2.1.4 ($output_file, $CMAKE_BUILD_TYPE, $sdk_name arm64)..."
  ARCHFLAGS='-arch arm64' cmake \
    -S "$BUILD_DIR/unicorn-2.1.4" \
    -B "$BUILD_DIR/$build_subdir" \
    -DCMAKE_SYSTEM_NAME=iOS \
    -DCMAKE_OSX_SYSROOT="$sdkroot" \
    -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0 \
    -DCMAKE_C_FLAGS="-target $c_target" \
    -DCMAKE_BUILD_TYPE="$CMAKE_BUILD_TYPE" \
    -DBUILD_SHARED_LIBS=OFF \
    -DUNICORN_ARCH=aarch64 \
    -DUNICORN_INTERPRETER=ON \
    -DUNICORN_BUILD_TESTS=OFF \
    -DUNICORN_INSTALL=OFF

  grep -Eq '^UNICORN_INTERPRETER:BOOL=ON$' "$BUILD_DIR/$build_subdir/CMakeCache.txt"

  cmake --build "$BUILD_DIR/$build_subdir" --parallel "$(sysctl -n hw.ncpu)"
  cp "$BUILD_DIR/$build_subdir/libunicorn.a" "$output_file"
}

if [ "$NEED_IOS_UNICORN" -eq 1 ] || [ "$NEED_SIM_UNICORN" -eq 1 ]; then
  echo "==> [1/3] Fetching and patching Unicorn 2.1.4..."
  UNICORN_TAR="$BUILD_DIR/unicorn-2.1.4.tar.gz"
  curl -fL --retry 3 \
    https://github.com/unicorn-engine/unicorn/archive/refs/tags/2.1.4.tar.gz \
    -o "$UNICORN_TAR"
  echo "ea8863f095a0136388694e5a6063afd9bb7650e30243dd6251af59c5ce5601f4  $UNICORN_TAR" | shasum -a 256 -c -
  tar -xzf "$UNICORN_TAR" -C "$BUILD_DIR"

  patch -d "$BUILD_DIR/unicorn-2.1.4" -p1 < "$ROOT_DIR/scripts/patches/unicorn-ios.patch"

  if [ "$NEED_IOS_UNICORN" -eq 1 ]; then
    build_unicorn_lib iphoneos arm64-apple-ios15.0 unicorn-build-ios "$FRAMEWORKS_DIR/libunicorn.a"
  fi
  if [ "$NEED_SIM_UNICORN" -eq 1 ]; then
    build_unicorn_lib iphonesimulator arm64-apple-ios15.0-simulator unicorn-build-sim "$FRAMEWORKS_DIR/libunicorn-sim.a"
  fi
fi

echo "==> [2/3] Syncing Core Go dependencies with latest majd/ipatool/v2..."
cd "$ROOT_DIR/Core"
go mod edit -dropreplace github.com/majd/ipatool/v2 >/dev/null 2>&1 || true
go get github.com/majd/ipatool/v2@main
go mod tidy
go get golang.org/x/mobile/bind@latest

IPATOOL_SRC_DIR="$(go list -m -f '{{.Dir}}' github.com/majd/ipatool/v2)"
IPATOOL_PATCH_DIR="$BUILD_DIR/ipatool-patched"
cp -R "$IPATOOL_SRC_DIR" "$IPATOOL_PATCH_DIR"
chmod -R u+w "$IPATOOL_PATCH_DIR"

echo "==> Applying performance patches to majd/ipatool/v2 (avoid redundant Unicorn TCI VMs)..."
python3 - "$IPATOOL_PATCH_DIR" <<'PYEOF'
import pathlib
import sys

root = pathlib.Path(sys.argv[1])

def patch_file(rel_path: str, old: str, new: str) -> None:
    p = root / rel_path
    text = p.read_text(encoding="utf-8")
    if old not in text:
        raise RuntimeError(f"Expected snippet not found in {rel_path}")
    p.write_text(text.replace(old, new, 1), encoding="utf-8")

# 1. Bypass Unicorn VM for direct HTTP transfers ("transfer"), bodyless unsigned GETs, and XML/raw POSTs ("downloaddispatch", "volumeStoreDownloadProduct", "ownedApps").
patch_file(
    "internal/store/backend.go",
    """\t"context"
\t"encoding/hex\"""",
    """\t"context"
\t"encoding/base64"
\t"encoding/hex\"""",
)

patch_file(
    "internal/store/backend.go",
    """\tapphttp "github.com/majd/ipatool/v2/pkg/http"
)""",
    """\tapphttp "github.com/majd/ipatool/v2/pkg/http"
\t"howett.net/plist"
)""",
)

patch_file(
    "internal/store/backend.go",
    """\tif e.operation == "bag-direct" {
\t\tdirect, err := http.NewRequestWithContext(ctx, request.Method, request.URL, bytes.NewReader(body))
\t\tif err != nil {
\t\t\treturn nil, fmt.Errorf("create Store request: %w", err)
\t\t}

\t\tfor key, value := range request.Headers {
\t\t\tdirect.Header.Set(key, value)
\t\t}

\t\tif direct.Header.Get("User-Agent") == "" {
\t\t\tdirect.Header.Set("User-Agent", apphttp.DefaultUserAgent)
\t\t}

\t\treturn e.backend.requestTransport(emulator.Request{Operation: "authenticate", Timeout: request.Timeout})(direct)
\t}""",
    """\tif e.operation == "bag-direct" {
\t\tdirect, err := http.NewRequestWithContext(ctx, request.Method, request.URL, bytes.NewReader(body))
\t\tif err != nil {
\t\t\treturn nil, fmt.Errorf("create Store request: %w", err)
\t\t}

\t\tfor key, value := range request.Headers {
\t\t\tdirect.Header.Set(key, value)
\t\t}

\t\tif direct.Header.Get("User-Agent") == "" {
\t\t\tdirect.Header.Set("User-Agent", apphttp.DefaultUserAgent)
\t\t}

\t\treturn e.backend.requestTransport(emulator.Request{Operation: "authenticate", Timeout: request.Timeout})(direct)
\t}

\tif e.operation == "request" && strings.EqualFold(request.Method, http.MethodGet) && request.Payload == nil && request.ActionSigner == nil && len(body) == 0 {
\t\tdirect, err := http.NewRequestWithContext(ctx, request.Method, request.URL, nil)
\t\tif err != nil {
\t\t\treturn nil, fmt.Errorf("create Store request: %w", err)
\t\t}

\t\tfor key, value := range request.Headers {
\t\t\tdirect.Header.Set(key, value)
\t\t}

\t\tif direct.Header.Get("User-Agent") == "" {
\t\t\tdirect.Header.Set("User-Agent", apphttp.DefaultUserAgent)
\t\t}

\t\ttimeout := request.Timeout
\t\tif timeout == 0 {
\t\t\ttimeout = 30 * time.Second
\t\t}

\t\tclient := &http.Client{Transport: e.backend.transport, Timeout: timeout, Jar: e.backend.jar}
\t\treturn client.Do(direct)
\t}

\tif e.operation == "request" && strings.EqualFold(request.Method, http.MethodPost) {
\t\tvar payloadBytes []byte
\t\thandleDirect := false
\t\tif xmlPayload, ok := request.Payload.(*apphttp.XMLPayload); ok && request.ActionSigner == nil &&
\t\t\t(strings.Contains(request.URL, "downloaddispatch.itunes.apple.com") || strings.Contains(request.URL, "volumeStoreDownloadProduct")) {
\t\t\tencoded, err := plist.Marshal(xmlPayload.Content, plist.XMLFormat)
\t\t\tif err != nil {
\t\t\t\treturn nil, fmt.Errorf("encode download plist: %w", err)
\t\t\t}
\t\t\tpayloadBytes = encoded
\t\t\thandleDirect = true
\t\t} else if strings.Contains(request.URL, "pd.itunes.apple.com") {
\t\t\tpayloadBytes = body
\t\t\thandleDirect = true
\t\t}
\t\tif handleDirect {
\t\t\tdirect, err := http.NewRequestWithContext(ctx, http.MethodPost, request.URL, bytes.NewReader(payloadBytes))
\t\t\tif err != nil {
\t\t\t\treturn nil, fmt.Errorf("create Store POST request: %w", err)
\t\t\t}
\t\t\tfor key, value := range request.Headers {
\t\t\t\tdirect.Header.Set(key, value)
\t\t\t}
\t\t\tif direct.Header.Get("User-Agent") == "" {
\t\t\t\tdirect.Header.Set("User-Agent", apphttp.DefaultUserAgent)
\t\t\t}
\t\t\tif request.ActionSigner != nil {
\t\t\t\tsig, err := request.ActionSigner.Sign(payloadBytes)
\t\t\t\tif err != nil {
\t\t\t\t\treturn nil, fmt.Errorf("sign Store POST request: %w", err)
\t\t\t\t}
\t\t\t\tdirect.Header.Set("X-Apple-ActionSignature", base64.StdEncoding.EncodeToString(sig))
\t\t\t}
\t\t\ttimeout := request.Timeout
\t\t\tif timeout == 0 {
\t\t\t\ttimeout = 30 * time.Second
\t\t\t}
\t\t\tclient := &http.Client{Transport: e.backend.transport, Timeout: timeout, Jar: e.backend.jar}
\t\t\tif request.NoRedirects {
\t\t\t\tclient.CheckRedirect = func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }
\t\t\t}
\t\t\treturn client.Do(direct)
\t\t}
\t}""",
)

patch_file(
    "internal/store/backend.go",
    """\tif e.operation == "sap" {
\t\treturn e.backend.requestTransport(emulator.Request{Operation: "authenticate"})(request)
\t}""",
    """\tif e.operation == "sap" {
\t\treturn e.backend.requestTransport(emulator.Request{Operation: "authenticate"})(request)
\t}

\tif e.operation == "transfer" {
\t\tif request.Header.Get("User-Agent") == "" {
\t\t\trequest.Header.Set("User-Agent", apphttp.DefaultUserAgent)
\t\t}
\t\tif e.backend.jar != nil && request.Header.Get("Cookie") == "" && request.URL != nil {
\t\t\tfor _, cookie := range e.backend.jar.Cookies(request.URL) {
\t\t\t\trequest.AddCookie(cookie)
\t\t\t}
\t\t}
\t\tclient := &http.Client{Transport: e.backend.transport}
\t\treturn client.Do(request)
\t}""",
)

# 2. Do not invalidate/regenerate kbsync when Apple explicitly returns LicenseNotFound or PasswordTokenExpired.
patch_file(
    "pkg/appstore/appstore_kbsync.go",
    """\tif cached := t.cachedKBSync(dsid, guid); cached != "" {
\t\tres, err := t.sendEntDownloadRequest(ctx, endpoint, acc, app, guid, versionID, hardwareID, cached)
\t\tif err == nil {
\t\t\treturn res, nil
\t\t}

\t\tif ctx.Err() != nil {
\t\t\treturn res, fmt.Errorf("ent/download canceled: %w", ctx.Err())
\t\t}

\t\t// Retry a rejected cached blob once, bypassing the cache even if its
\t\t// persistent entry could not be removed. Fresh blobs are never retried.
\t\tt.invalidateKBSync(dsid, guid, cached)
\t}""",
    """\tif cached := t.cachedKBSync(dsid, guid); cached != "" {
\t\tres, err := t.sendEntDownloadRequest(ctx, endpoint, acc, app, guid, versionID, hardwareID, cached)
\t\tif err == nil {
\t\t\treturn res, nil
\t\t}

\t\tif res.Data.FailureType == FailureTypeLicenseNotFound || res.Data.FailureType == FailureTypePasswordTokenExpired {
\t\t\treturn res, err
\t\t}

\t\tif ctx.Err() != nil {
\t\t\treturn res, fmt.Errorf("ent/download canceled: %w", ctx.Err())
\t\t}

\t\t// Retry a rejected cached blob once, bypassing the cache even if its
\t\t// persistent entry could not be removed. Fresh blobs are never retried.
\t\tt.invalidateKBSync(dsid, guid, cached)
\t}""",
)

# 3. Surface definitive LicenseNotFound / PasswordTokenExpired immediately from sendPreferredDownload without falling back to volumeStore.
patch_file(
    "pkg/appstore/appstore_download_product.go",
    """\t\t\tif bag.EntDownloadEndpoint != "" {
\t\t\t\tres, resolvedPlatform, err := t.sendPreferredDownload(ctx, bag.EntDownloadEndpoint, acc, app, guid, externalVersionID, platform)
\t\t\t\tif err == nil {
\t\t\t\t\treturn res, resolvedPlatform, nil
\t\t\t\t}
\t\t\t}""",
    """\t\t\tif bag.EntDownloadEndpoint != "" {
\t\t\t\tres, resolvedPlatform, err := t.sendPreferredDownload(ctx, bag.EntDownloadEndpoint, acc, app, guid, externalVersionID, platform)
\t\t\t\tif err == nil || res.Data.FailureType == FailureTypeLicenseNotFound || res.Data.FailureType == FailureTypePasswordTokenExpired {
\t\t\t\t\treturn res, resolvedPlatform, nil
\t\t\t\t}
\t\t\t}""",
)

# 4. Write contiguous .ipa.tmp (parallel = false) so pause never discards partial chunks, and cache download tickets for instant resume.
patch_file(
    "pkg/appstore/appstore_download.go",
    """\t"strconv"
\t"strings"

\t"github.com/schollz/progressbar/v3\"""",
    """\t"strconv"
\t"strings"
\t"sync"
\t"time"

\t"github.com/schollz/progressbar/v3\"""",
)

patch_file(
    "pkg/appstore/appstore_download.go",
    """\tres, resolvedPlatform, err := t.sendDownloadProduct(input.Context, input.Account, input.App, guid, externalVersionID, input.Platform)
\tif err != nil {
\t\treturn DownloadOutput{}, err
\t}

\tif res.Data.FailureType == FailureTypePasswordTokenExpired ||
\t\tres.Data.FailureType == FailureTypeSignInRequired ||
\t\tres.Data.FailureType == FailureTypeDeviceVerificationFailed ||
\t\tres.Data.FailureType == FailureTypeLicenseAlreadyExists {
\t\treturn DownloadOutput{}, ErrPasswordTokenExpired
\t}

\tif res.Data.FailureType == FailureTypeLicenseNotFound {
\t\treturn DownloadOutput{}, ErrLicenseRequired
\t}

\tif res.Data.CustomerMessage != "" && (res.Data.FailureType != "" || len(res.Data.Items) == 0) {
\t\treturn DownloadOutput{}, NewErrorWithMetadata(fmt.Errorf("received error: %s", res.Data.CustomerMessage), res)
\t}

\tif res.Data.FailureType != "" {
\t\treturn DownloadOutput{}, NewErrorWithMetadata(fmt.Errorf("received error: %s", res.Data.FailureType), res)
\t}

\tif len(res.Data.Items) == 0 {
\t\treturn DownloadOutput{}, NewErrorWithMetadata(errors.New("invalid response"), res)
\t}

\titem := res.Data.Items[0]""",
    """\titem, resolvedPlatform, usedCachedTicket, ticketKey, err := t.resolveOrGetCachedTicket(input.Context, input.Account, input.App, guid, externalVersionID, input.Platform)
\tif err != nil {
\t\treturn DownloadOutput{}, err
\t}""",
)

patch_file(
    "pkg/appstore/appstore_download.go",
    """\ttmpPath := fmt.Sprintf("%s.tmp", destination)

\tif err := t.downloadFile(input.Context, item.URL, tmpPath, input.Progress); err != nil {
\t\treturn DownloadOutput{}, fmt.Errorf("failed to download file: %w", err)
\t}""",
    """\ttmpPath := fmt.Sprintf("%s.tmp", destination)

\tif err := t.downloadFile(input.Context, item.URL, tmpPath, input.Progress); err != nil {
\t\tif usedCachedTicket && (input.Context == nil || input.Context.Err() == nil) {
\t\t\tinvalidateCachedDownloadTicket(ticketKey)
\t\t\tif freshItem, freshPlatform, _, _, rErr := t.resolveOrGetCachedTicket(input.Context, input.Account, input.App, guid, externalVersionID, input.Platform); rErr == nil {
\t\t\t\titem = freshItem
\t\t\t\tresolvedPlatform = freshPlatform
\t\t\t\terr = t.downloadFile(input.Context, item.URL, tmpPath, input.Progress)
\t\t\t}
\t\t}
\t\tif err != nil {
\t\t\treturn DownloadOutput{}, fmt.Errorf("failed to download file: %w", err)
\t\t}
\t}
\tinvalidateCachedDownloadTicket(ticketKey)""",
)

patch_file(
    "pkg/appstore/appstore_download.go",
    """\terr := t.downloadFileAttempt(ctx, src, dst, progress, true, "")""",
    """\terr := t.downloadFileAttempt(ctx, src, dst, progress, false, "")""",
)

download_go_path = root / "pkg/appstore/appstore_download.go"
download_go_path.write_text(
    download_go_path.read_text(encoding="utf-8")
    + """

type cachedDownloadTicket struct {
\titem             downloadItemResult
\tresolvedPlatform Platform
\texpiresAt        time.Time
}

var (
\tdownloadTicketCacheMu sync.Mutex
\tdownloadTicketCache   = map[string]cachedDownloadTicket{}
)

func downloadTicketKey(acc Account, app App, externalVersionID string, platform Platform) string {
\treturn fmt.Sprintf("%s|%d|%s|%s", acc.DirectoryServicesID, app.ID, externalVersionID, platform)
}

func invalidateCachedDownloadTicket(key string) {
\tdownloadTicketCacheMu.Lock()
\tdelete(downloadTicketCache, key)
\tdownloadTicketCacheMu.Unlock()
}

func (t *appstore) resolveOrGetCachedTicket(ctx context.Context, acc Account, app App, guid, externalVersionID string, platform Platform) (downloadItemResult, Platform, bool, string, error) {
\tkey := downloadTicketKey(acc, app, externalVersionID, platform)
\tdownloadTicketCacheMu.Lock()
\tif entry, ok := downloadTicketCache[key]; ok && time.Now().Before(entry.expiresAt) {
\t\tdownloadTicketCacheMu.Unlock()
\t\treturn entry.item, entry.resolvedPlatform, true, key, nil
\t}
\tdownloadTicketCacheMu.Unlock()

\tres, resolvedPlatform, err := t.sendDownloadProduct(ctx, acc, app, guid, externalVersionID, platform)
\tif err != nil {
\t\treturn downloadItemResult{}, platform, false, key, err
\t}

\tif res.Data.FailureType == FailureTypePasswordTokenExpired ||
\t\tres.Data.FailureType == FailureTypeSignInRequired ||
\t\tres.Data.FailureType == FailureTypeDeviceVerificationFailed ||
\t\tres.Data.FailureType == FailureTypeLicenseAlreadyExists {
\t\treturn downloadItemResult{}, platform, false, key, ErrPasswordTokenExpired
\t}

\tif res.Data.FailureType == FailureTypeLicenseNotFound {
\t\treturn downloadItemResult{}, platform, false, key, ErrLicenseRequired
\t}

\tif res.Data.CustomerMessage != "" && (res.Data.FailureType != "" || len(res.Data.Items) == 0) {
\t\treturn downloadItemResult{}, platform, false, key, NewErrorWithMetadata(fmt.Errorf("received error: %s", res.Data.CustomerMessage), res)
\t}

\tif res.Data.FailureType != "" {
\t\treturn downloadItemResult{}, platform, false, key, NewErrorWithMetadata(fmt.Errorf("received error: %s", res.Data.FailureType), res)
\t}

\tif len(res.Data.Items) == 0 {
\t\treturn downloadItemResult{}, platform, false, key, NewErrorWithMetadata(errors.New("invalid response"), res)
\t}

\titem := res.Data.Items[0]
\tdownloadTicketCacheMu.Lock()
\tif len(downloadTicketCache) > 32 {
\t\tnow := time.Now()
\t\tfor k, v := range downloadTicketCache {
\t\t\tif now.After(v.expiresAt) {
\t\t\t\tdelete(downloadTicketCache, k)
\t\t\t}
\t\t}
\t}
\tdownloadTicketCache[key] = cachedDownloadTicket{
\t\titem:             item,
\t\tresolvedPlatform: resolvedPlatform,
\t\texpiresAt:        time.Now().Add(2 * time.Hour),
\t}
\tdownloadTicketCacheMu.Unlock()

\treturn item, resolvedPlatform, false, key, nil
}
""",
    encoding="utf-8",
)

# 5. Cache urlBag in memory and pre-warm StoreAMD proof for faster download starts.
patch_file(
    "pkg/appstore/appstore_bag.go",
    """\t"strconv"
\t"strings"

\t"github.com/majd/ipatool/v2/pkg/http\"""",
    """\t"strconv"
\t"strings"
\t"sync"

\t"github.com/majd/ipatool/v2/pkg/http\"""",
)

patch_file(
    "pkg/appstore/appstore_bag.go",
    """func (t *appstore) fetchURLBag(guid string) (urlBag, error) {
\tres, err := t.bagClient.Send(t.bagRequest(guid))
\tif err != nil {
\t\treturn urlBag{}, fmt.Errorf("failed to send http request: %w", err)
\t}

\tif res.StatusCode != gohttp.StatusOK {
\t\treturn urlBag{}, fmt.Errorf("received unexpected status code: %d", res.StatusCode)
\t}

\tbag := res.Data.URLBag
\tif bag.TermsInfoEndpoint == "" {
\t\tbag.TermsInfoEndpoint = res.Data.TermsInfoEndpoint
\t}

\tif bag.TermsCheckEndpoint == "" {
\t\tbag.TermsCheckEndpoint = res.Data.TermsCheckEndpoint
\t}

\tif bag.AuthEndpoint != "" || bag.EntDownloadEndpoint != "" ||
\t\tbag.RedownloadEndpoint != "" || bag.UpdateEndpoint != "" ||
\t\tbag.SAPSetupEndpoint != "" || bag.SAPSetupCertEndpoint != "" ||
\t\tbag.SAPVersion != "" {
\t\treturn bag, nil
\t}

\treturn urlBag{
\t\tAuthEndpoint:         res.Data.AuthEndpoint,
\t\tEntDownloadEndpoint:  res.Data.EntDownloadEndpoint,
\t\tRedownloadEndpoint:   res.Data.RedownloadEndpoint,
\t\tUpdateEndpoint:       res.Data.UpdateEndpoint,
\t\tSAPSetupEndpoint:     res.Data.SAPSetupEndpoint,
\t\tSAPSetupCertEndpoint: res.Data.SAPSetupCertEndpoint,
\t\tSAPVersion:           res.Data.SAPVersion,
\t\tTermsInfoEndpoint:    bag.TermsInfoEndpoint,
\t\tTermsCheckEndpoint:   bag.TermsCheckEndpoint,
\t}, nil
}""",
    """var (
\turlBagCacheMu sync.Mutex
\turlBagCache   = map[string]urlBag{}
)

func (t *appstore) fetchURLBag(guid string) (urlBag, error) {
\turlBagCacheMu.Lock()
\tif cached, ok := urlBagCache[guid]; ok {
\t\turlBagCacheMu.Unlock()
\t\treturn cached, nil
\t}
\turlBagCacheMu.Unlock()

\tres, err := t.bagClient.Send(t.bagRequest(guid))
\tif err != nil {
\t\treturn urlBag{}, fmt.Errorf("failed to send http request: %w", err)
\t}

\tif res.StatusCode != gohttp.StatusOK {
\t\treturn urlBag{}, fmt.Errorf("received unexpected status code: %d", res.StatusCode)
\t}

\tbag := res.Data.URLBag
\tif bag.TermsInfoEndpoint == "" {
\t\tbag.TermsInfoEndpoint = res.Data.TermsInfoEndpoint
\t}

\tif bag.TermsCheckEndpoint == "" {
\t\tbag.TermsCheckEndpoint = res.Data.TermsCheckEndpoint
\t}

\tresolved := bag
\tif !(bag.AuthEndpoint != "" || bag.EntDownloadEndpoint != "" ||
\t\tbag.RedownloadEndpoint != "" || bag.UpdateEndpoint != "" ||
\t\tbag.SAPSetupEndpoint != "" || bag.SAPSetupCertEndpoint != "" ||
\t\tbag.SAPVersion != "") {
\t\tresolved = urlBag{
\t\t\tAuthEndpoint:         res.Data.AuthEndpoint,
\t\t\tEntDownloadEndpoint:  res.Data.EntDownloadEndpoint,
\t\t\tRedownloadEndpoint:   res.Data.RedownloadEndpoint,
\t\t\tUpdateEndpoint:       res.Data.UpdateEndpoint,
\t\t\tSAPSetupEndpoint:     res.Data.SAPSetupEndpoint,
\t\t\tSAPSetupCertEndpoint: res.Data.SAPSetupCertEndpoint,
\t\t\tSAPVersion:           res.Data.SAPVersion,
\t\t\tTermsInfoEndpoint:    bag.TermsInfoEndpoint,
\t\t\tTermsCheckEndpoint:   bag.TermsCheckEndpoint,
\t\t}
\t}

\turlBagCacheMu.Lock()
\turlBagCache[guid] = resolved
\turlBagCacheMu.Unlock()

\tif resolved.EntDownloadEndpoint != "" {
\t\tgo t.prewarmDownloadAMDProof(resolved.EntDownloadEndpoint+"?guid="+guid, guid)
\t}

\treturn resolved, nil
}""",
)

patch_file(
    "pkg/appstore/appstore_amd.go",
    """import (
\t"context"
\t"errors"
\t"fmt"
\t"net/url"
\t"strings"

\t"github.com/majd/ipatool/v2/internal/storeauth"
)""",
    """import (
\t"context"
\t"encoding/hex"
\t"errors"
\t"fmt"
\t"maps"
\t"net/url"
\t"strings"
\t"sync"
\t"time"

\t"github.com/majd/ipatool/v2/internal/storeauth"
)

type prewarmedAMDEntry struct {
\tproof     map[string]string
\texpiresAt time.Time
}

var (
\tamdWarmMu      sync.Mutex
\tamdWarmCache   = map[string]prewarmedAMDEntry{}
\tamdWarmInFlight = map[string]bool{}
)

func (t *appstore) prewarmDownloadAMDProof(endpoint, guid string) {
\tif t.keychain == nil || endpoint == "" || guid == "" {
\t\treturn
\t}
\thardwareID, err := hex.DecodeString(guid)
\tif err != nil || len(hardwareID) != 6 || !isStoreAMDCommerceURL(endpoint) {
\t\treturn
\t}
\tcacheKey := endpoint + "|" + strings.ToLower(guid)
\tamdWarmMu.Lock()
\tif entry, ok := amdWarmCache[cacheKey]; ok && time.Now().Before(entry.expiresAt) {
\t\tamdWarmMu.Unlock()
\t\treturn
\t}
\tif amdWarmInFlight[cacheKey] {
\t\tamdWarmMu.Unlock()
\t\treturn
\t}
\tamdWarmInFlight[cacheKey] = true
\tamdWarmMu.Unlock()

\tdefer func() {
\t\tamdWarmMu.Lock()
\t\tdelete(amdWarmInFlight, cacheKey)
\t\tamdWarmMu.Unlock()
\t}()

\tctx, cancel := context.WithTimeout(context.Background(), 45*time.Second)
\tdefer cancel()

\tproof, err := t.generateAndPersistAMDProof(ctx, endpoint, hardwareID)
\tif err != nil || len(proof) == 0 {
\t\treturn
\t}

\tamdWarmMu.Lock()
\tamdWarmCache[cacheKey] = prewarmedAMDEntry{
\t\tproof:     maps.Clone(proof),
\t\texpiresAt: time.Now().Add(90 * time.Second),
\t}
\tamdWarmMu.Unlock()
}""",
)

patch_file(
    "pkg/appstore/appstore_amd.go",
    """\tt.authStateMu.Lock()
\tdefer t.authStateMu.Unlock()

\tif len(t.anisetteState) == 0 && t.keychain != nil {
\t\tt.anisetteState, _ = t.keychain.Get(anisetteKeychainKey)
\t}

\tproof, state, err := storeauth.StoreAMDHeaders(ctx, t.anisetteState, endpoint, hardwareID)
\tif err != nil {
\t\treturn nil, fmt.Errorf("generate Store AMD proof: %w", err)
\t}

\tif t.keychain == nil {
\t\treturn nil, errors.New("keychain is not configured")
\t}

\tif err = t.keychain.Set(anisetteKeychainKey, state); err != nil {
\t\treturn nil, fmt.Errorf("save Store AMD state: %w", err)
\t}

\tt.anisetteState = state

\treturn proof, nil
}""",
    """\tguidHex := hex.EncodeToString(hardwareID)
\tcacheKey := endpoint + "|" + strings.ToLower(guidHex)

\tamdWarmMu.Lock()
\tif entry, ok := amdWarmCache[cacheKey]; ok {
\t\tdelete(amdWarmCache, cacheKey)
\t\tif time.Now().Before(entry.expiresAt) {
\t\t\tamdWarmMu.Unlock()
\t\t\tgo func() {
\t\t\t\ttime.Sleep(1500 * time.Millisecond)
\t\t\t\tt.prewarmDownloadAMDProof(endpoint, guidHex)
\t\t\t}()
\t\t\treturn entry.proof, nil
\t\t}
\t}
\tamdWarmMu.Unlock()

\tproof, err := t.generateAndPersistAMDProof(ctx, endpoint, hardwareID)
\tif err != nil {
\t\treturn nil, err
\t}

\tgo func() {
\t\ttime.Sleep(1500 * time.Millisecond)
\t\tt.prewarmDownloadAMDProof(endpoint, guidHex)
\t}()

\treturn proof, nil
}

func (t *appstore) generateAndPersistAMDProof(ctx context.Context, endpoint string, hardwareID []byte) (map[string]string, error) {
\tt.authStateMu.Lock()
\tdefer t.authStateMu.Unlock()

\tif len(t.anisetteState) == 0 && t.keychain != nil {
\t\tt.anisetteState, _ = t.keychain.Get(anisetteKeychainKey)
\t}

\tproof, state, err := storeauth.StoreAMDHeaders(ctx, t.anisetteState, endpoint, hardwareID)
\tif err != nil {
\t\treturn nil, fmt.Errorf("generate Store AMD proof: %w", err)
\t}

\tif t.keychain == nil {
\t\treturn nil, errors.New("keychain is not configured")
\t}

\tif err = t.keychain.Set(anisetteKeychainKey, state); err != nil {
\t\treturn nil, fmt.Errorf("save Store AMD state: %w", err)
\t}

\tt.anisetteState = state

\treturn proof, nil
}""",
)

# 6. Inject Sinfs in the same ZIP pass inside applyPatches to avoid rewriting large .ipa archives twice.
patch_file(
    "pkg/appstore/appstore_download.go",
    """\terr = t.writeMetadata(item.Metadata, acc, dstZip)
\tif err != nil {
\t\treturn fmt.Errorf("failed to write metadata: %w", err)
\t}

\treturn nil
}""",
    """\terr = t.writeMetadata(item.Metadata, acc, dstZip)
\tif err != nil {
\t\treturn fmt.Errorf("failed to write metadata: %w", err)
\t}

\tif len(item.Sinfs) > 0 {
\t\tbundleName, err := t.readBundleName(srcZip)
\t\tif err != nil {
\t\t\treturn fmt.Errorf("failed to read bundle name: %w", err)
\t\t}

\t\tmanifest, err := t.readManifestPlist(srcZip)
\t\tif err != nil {
\t\t\treturn fmt.Errorf("failed to read manifest plist: %w", err)
\t\t}

\t\tinfo, err := t.readInfoPlist(srcZip)
\t\tif err != nil {
\t\t\treturn fmt.Errorf("failed to read info plist: %w", err)
\t\t}

\t\tif manifest != nil {
\t\t\terr = t.replicateSinfFromManifest(*manifest, dstZip, item.Sinfs, bundleName)
\t\t} else if info != nil {
\t\t\terr = t.replicateSinfFromInfo(*info, dstZip, item.Sinfs, bundleName)
\t\t} else {
\t\t\terr = errors.New("package contains neither Manifest.plist nor Info.plist")
\t\t}

\t\tif err != nil {
\t\t\treturn fmt.Errorf("failed to replicate sinf: %w", err)
\t\t}
\t}

\treturn nil
}""",
)

patch_file(
    "pkg/appstore/appstore_download.go",
    """\treturn DownloadOutput{
\t\tDestinationPath: destination,
\t\tSinfs:           item.Sinfs,
\t}, nil""",
    """\treturn DownloadOutput{
\t\tDestinationPath: destination,
\t\tSinfs:           nil,
\t}, nil""",
)

# 7. Optimize OwnedApps: query only iOS/iPadOS storefront (,34) when platform is not macOS, and cache pages > 1.
patch_file(
    "pkg/appstore/appstore_owned_apps.go",
    """\t"strconv"
\t"strings"
\t"time\"""",
    """\t"strconv"
\t"strings"
\t"sync"
\t"time\"""",
)

patch_file(
    "pkg/appstore/appstore_owned_apps.go",
    """func (t *appstore) OwnedApps(input OwnedAppsInput) (OwnedAppsOutput, error) {
\tinput, err := normalizeOwnedAppsInput(input)
\tif err != nil {
\t\treturn OwnedAppsOutput{}, err
\t}

\tmacAddress, err := t.machine.MacAddress()""",
    """type ownedAppsCacheEntry struct {
\tapps      []App
\texpiresAt time.Time
}

var (
\townedAppsCacheMu sync.Mutex
\townedAppsCache   = map[string]ownedAppsCacheEntry{}
)

func filterAndPaginateOwnedApps(apps []App, input OwnedAppsInput) OwnedAppsOutput {
\tfiltered := append([]App(nil), apps...)
\tif input.Platform != "" {
\t\tfiltered = slices.DeleteFunc(filtered, func(app App) bool {
\t\t\treturn !slices.Contains(app.Platforms, input.Platform)
\t\t})
\t}
\tfiltered = ownedAppsSortedByPurchaseDate(filtered)
\tpageApps := ownedAppsPage(filtered, input.Page, input.Limit)
\treturn OwnedAppsOutput{
\t\tCount:      len(pageApps),
\t\tTotalCount: len(filtered),
\t\tPage:       input.Page,
\t\tResults:    pageApps,
\t}
}

func (t *appstore) OwnedApps(input OwnedAppsInput) (OwnedAppsOutput, error) {
\tinput, err := normalizeOwnedAppsInput(input)
\tif err != nil {
\t\treturn OwnedAppsOutput{}, err
\t}

\tcacheKey := input.Account.DirectoryServicesID + "|" + input.Account.StoreFront + "|" + string(input.Platform)
\tif input.Page > 1 {
\t\townedAppsCacheMu.Lock()
\t\tif entry, ok := ownedAppsCache[cacheKey]; ok && time.Now().Before(entry.expiresAt) {
\t\t\townedAppsCacheMu.Unlock()
\t\t\treturn filterAndPaginateOwnedApps(entry.apps, input), nil
\t\t}
\t\townedAppsCacheMu.Unlock()
\t}

\tmacAddress, err := t.machine.MacAddress()""",
)

patch_file(
    "pkg/appstore/appstore_owned_apps.go",
    """\tapps, fetchErr := t.fetchOwnedApps(input.Account, guid, signer)
\tif input.Platform != "" {
\t\tapps = slices.DeleteFunc(apps, func(app App) bool {
\t\t\treturn !slices.Contains(app.Platforms, input.Platform)
\t\t})
\t}

\tapps = ownedAppsSortedByPurchaseDate(apps)
\tpageApps := ownedAppsPage(apps, input.Page, input.Limit)
\toutput := OwnedAppsOutput{
\t\tCount:      len(pageApps),
\t\tTotalCount: len(apps),
\t\tPage:       input.Page,
\t\tResults:    pageApps,
\t}""",
    """\tapps, fetchErr := t.fetchOwnedApps(input.Account, guid, signer)
\tif fetchErr == nil {
\t\townedAppsCacheMu.Lock()
\t\townedAppsCache[cacheKey] = ownedAppsCacheEntry{
\t\t\tapps:      append([]App(nil), apps...),
\t\t\texpiresAt: time.Now().Add(3 * time.Minute),
\t\t}
\t\townedAppsCacheMu.Unlock()
\t}
\toutput := filterAndPaginateOwnedApps(apps, input)""",
)

patch_file(
    "pkg/appstore/appstore_owned_apps.go",
    """\tfor _, store := range []string{"34", "13"} {""",
    """\tfor _, store := range []string{"34"} {""",
)
print("Successfully patched majd/ipatool/v2 sources.")
PYEOF

go mod edit -replace "github.com/majd/ipatool/v2=$IPATOOL_PATCH_DIR"


echo "==> [3/3] Building Ipatoolbridge.xcframework ($GOMOBILE_TARGET) via gomobile..."
rm -rf "$FRAMEWORKS_DIR/Ipatoolbridge.xcframework"
if [ -n "$GOMOBILE_LDFLAGS" ]; then
  gomobile bind \
    -target="$GOMOBILE_TARGET" \
    -iosversion=15.0 \
    -ldflags="$GOMOBILE_LDFLAGS" \
    -o "$FRAMEWORKS_DIR/Ipatoolbridge.xcframework" \
    ./ipatoolbridge
else
  gomobile bind \
    -target="$GOMOBILE_TARGET" \
    -iosversion=15.0 \
    -o "$FRAMEWORKS_DIR/Ipatoolbridge.xcframework" \
    ./ipatoolbridge
fi

echo "==> Done! Outputs ($CMAKE_BUILD_TYPE, target: $TARGET_PLATFORM):"
if [ "$BUILD_IOS" -eq 1 ]; then
  echo "    - $FRAMEWORKS_DIR/libunicorn.a"
fi
if [ "$BUILD_SIM" -eq 1 ]; then
  echo "    - $FRAMEWORKS_DIR/libunicorn-sim.a"
fi
echo "    - $FRAMEWORKS_DIR/Ipatoolbridge.xcframework"
