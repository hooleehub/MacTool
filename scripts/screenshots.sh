#!/bin/bash
# 默认仅在临时目录生成；只有明确传入 --publish 才更新仓库内的七张示例图。
set -euo pipefail
if [[ $# -gt 1 || ( $# -eq 1 && "$1" != --publish ) ]]; then
  echo "用法：$0 [--publish]" >&2
  exit 2
fi
cd "$(dirname "$0")/.."
tmp="$(mktemp -d "${TMPDIR:-/tmp}/MacToolSamples.XXXXXXXX")"
build="$tmp/build"
mkdir "$build"
# 只移除本脚本创建的独立构建目录；保留生成结果供核对。
trap 'rm -rf -- "$build"' EXIT
sources=()
while IFS= read -r -d '' file; do
  sources+=("$file")
done < <(find MacTool -type f -name '*.swift' -print0)
xcrun swiftc -j 4 -swift-version 5 -parse-as-library -D MACTOOL_SCREENSHOTS \
  -target "$(uname -m)-apple-macos15.0" "${sources[@]}" scripts/ScreenshotRenderer.swift \
  -o "$build/MacToolSamples"

# 不启动正式 App 或 XCTest；本地存储、示例文件和系统临时文件全部隔离。
mkdir "$build/home"
HOME="$build/home" CFFIXED_USER_HOME="$build/home" TMPDIR="$tmp/" \
  "$build/MacToolSamples" "$tmp" -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN -screenCleanShade black
names=(workbench monitor battery cleaner tools screenclean menubar)
for name in "${names[@]}"; do
  [[ -s "$tmp/Screenshots/$name.png" ]] || { echo "缺少截图：$name" >&2; exit 1; }
done
if [[ ${1:-} == --publish ]]; then
  [[ ! -L Screenshots ]] || { echo "拒绝写入符号链接目录" >&2; exit 1; }
  mkdir -p Screenshots
  for name in "${names[@]}"; do
    dest="Screenshots/$name.png"
    [[ ! -L "$dest" && ( ! -e "$dest" || -f "$dest" ) ]] || { echo "非普通文件：$dest" >&2; exit 1; }
  done
  for name in "${names[@]}"; do
    cp "$tmp/Screenshots/$name.png" "Screenshots/$name.png"
  done
  echo "已更新 $PWD/Screenshots"
fi
echo "$tmp/Screenshots"
