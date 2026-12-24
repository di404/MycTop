#!/bin/zsh
# ./build.sh           构建 build/MycTop.app
# ./build.sh install   构建并安装到 /Applications
set -euo pipefail
cd "${0:A:h}"

swift build -c release
app=build/MycTop.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Support/Info.plist "$app/Contents/"
cp Support/AppIcon.icns "$app/Contents/Resources/"
cp .build/release/MycTop "$app/Contents/MacOS/"

identity=$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')
codesign --force --sign "${identity:--}" "$app"

if [[ "${1:-}" == install ]]; then
  # 先删除再复制：正在运行的旧版本继续使用原来的文件，不会因为签名变化而崩溃
  rm -rf /Applications/MycTop.app
  ditto "$app" /Applications/MycTop.app
  rm -rf "$app"  # 避免聚焦搜索里出现两个 MycTop
  echo "已安装到 /Applications/MycTop.app"
fi
