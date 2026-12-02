#!/bin/bash

set -euo pipefail

usage() {
  cat <<'HELP'
使い方: ./install-ios.sh [--device UDID]

iPhone実機向けのRelease版を署名付きでビルドしてインストールします。
利用可能なiPhoneが1台なら自動で選択します。複数台の場合は --device UDID で指定してください。
初回の署名設定は README.ja.md の「コード署名」を参照してください。
HELP
}

requested_udid=""
case "${1:-}" in
  -h|--help) usage; exit 0 ;;
  --device)
    if [[ $# -ne 2 || -z "$2" || "$2" == -* ]]; then
      usage >&2
      exit 2
    fi
    requested_udid="$2"
    ;;
  "")
    if [[ $# -ne 0 ]]; then
      usage >&2
      exit 2
    fi
    ;;
  *) usage >&2; exit 2 ;;
esac

cd -- "$(dirname -- "${BASH_SOURCE[0]}")"

if ! command -v xcsift >/dev/null; then
  printf 'ビルドに必要な xcsift が見つかりません。\n' >&2
  exit 1
fi

# A paired iPhone can be available before CoreDevice opens its tunnel.
device_filter="properties.hardware.reality = 'physical' AND properties.hardware.deviceType = 'iPhone' AND (State BEGINSWITH 'available' OR State BEGINSWITH 'connected')"
devices_json="$(xcrun devicectl list devices --timeout 15 --filter "$device_filter" \
  --omit-deprecated-fields-in-json --quiet --json-output -)"

udid="$(python3 -c '
import json
import sys

requested_udid = sys.argv[1].casefold()
devices = [
    (device["properties"]["state"]["name"], device["properties"]["hardware"]["udid"])
    for device in json.load(sys.stdin)["result"]["devices"]
]
matches = [udid for _, udid in devices if not requested_udid or udid.casefold() == requested_udid]
if len(matches) == 1:
    print(matches[0])
    sys.exit(0)

if not devices:
    sys.exit("利用可能なiPhoneがありません。接続とMacへの信頼設定を確認してください。")
if requested_udid:
    print("指定したUDIDのiPhoneが見つかりません。", file=sys.stderr)
else:
    print("複数のiPhoneが見つかりました。--device UDID で指定してください。", file=sys.stderr)
for name, udid in devices:
    print(f"  {name} ({udid})", file=sys.stderr)
sys.exit(1)
' "$requested_udid" <<< "$devices_json")"

readonly derived_data=".build/DerivedData-ios-device"
readonly app_path="$derived_data/Build/Products/Release-iphoneos/SimpleMediaPlayer.app"

printf 'iPhone向けにReleaseビルドを作成します（%s）。\n' "$udid"
./scripts/ci-xcodebuild.sh iOS-device-release \
  -project SimpleMediaPlayer.xcodeproj \
  -scheme SimpleMediaPlayer \
  -configuration Release \
  -destination "platform=iOS,id=$udid" \
  -derivedDataPath "$derived_data" \
  -clonedSourcePackagesDirPath .build/SourcePackages \
  -xcconfig Configs/Signing.xcconfig \
  build

if [[ ! -d "$app_path" ]]; then
  printf 'ビルド済みのアプリが見つかりません。%s\n' "$app_path" >&2
  exit 1
fi

xcrun devicectl device install app --device "$udid" "$app_path"
printf 'iPhoneにインストールしました。ホーム画面から起動できます。\n'
