#!/usr/bin/env bash
# 构建前同步版本号，再执行 flutter build。
# 用法：
#   ./scripts/build.sh apk
#   ./scripts/build.sh appbundle
#   ./scripts/build.sh apk --release
#   WITH_TIME=1 ./scripts/build.sh apk   # 同日多次构建时带时分
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

TARGET="${1:-apk}"
shift || true

"$ROOT/scripts/sync_version.sh"
VER="$(grep -E '^version:' pubspec.yaml | head -1 | awk '{print $2}')"
echo "building $TARGET ($VER) ..."

FLUTTER="${FLUTTER_ROOT:-/home/jinsc/SDK/Flutter/flutter_3.44.6}/bin/flutter"
if [[ ! -x "$FLUTTER" ]]; then
  FLUTTER="$(command -v flutter)"
fi

exec "$FLUTTER" build "$TARGET" "$@"
