#!/bin/bash
# 保留 PlugIns (.appex) 并完整重签名的脚本
# ipa 文件、embedded.mobileprovision 请放在同一目录下
# 用法: ./resignWithPlugIns.sh <app.ipa> [-name <显示名称>] [-id <新BundleID>]
# 通过 security find-identity -p codesigning -v 查看证书
# 通过 codesign -dvvv Payload/xxx.app 查看签名信息

set -euo pipefail

if [ $# -lt 1 ] || ! [ -f "$1" ]; then
  echo "\"${1:-}\" 文件不存在"
  exit 1
fi

filename="$1"
shift

ipaName="${filename%.ipa}"
if [ "$ipaName" = "$filename" ]; then
  echo "\"${filename}\" 不是 ipa 文件"
  exit 1
fi

name=""
id=""

while [ "$#" -gt 0 ]; do
  case "$1" in
    -name)
      if [ -n "${2:-}" ]; then
        name="$2"
        shift 2
      else
        echo "Error: -name requires a value."
        exit 1
      fi
      ;;
    -id)
      if [ -n "${2:-}" ]; then
        id="$2"
        shift 2
      else
        echo "Error: -id requires a value."
        exit 1
      fi
      ;;
    *)
      echo "Unknown parameter passed: $1"
      exit 1
      ;;
  esac
done

cert="Apple Development: JiaHong Xu (9HREN3LD7L)"

ipaFilePath="$(realpath "$filename")"
path="$(dirname "$ipaFilePath")"
ipaFileName="$(basename "$ipaFilePath" .ipa)"
resignPath="${path}/${ipaFileName}"
provisionPath="${path}/embedded.mobileprovision"
profilePlist="${path}/profile.plist"
entitlementsPlist="${path}/entitlements.plist"
outIpa="${path}/${ipaFileName}New.ipa"

if [ ! -f "$provisionPath" ]; then
  echo "找不到描述文件：${provisionPath}"
  exit 1
fi

echo "IPA 文件路径：$ipaFilePath"
echo "IPA 解压目录：$resignPath"

## Step 1: 清理旧解压目录并解压 IPA
rm -rf "$resignPath"
mkdir -p "$resignPath"
unzip -q -o "$ipaFilePath" -d "$resignPath"

appDir="$(find "${resignPath}/Payload" -maxdepth 1 -type d -name "*.app" | head -n 1)"
if [ -z "$appDir" ]; then
  echo "没有找到 .app 目录"
  exit 1
fi
echo "appDir 目录：$appDir"

## Step 2: 移除旧签名与商店清单（保留 PlugIns，仅移除 Watch 与 SC_Info）
rm -rf "${appDir}/_CodeSignature"
rm -rf "${appDir}/CodeResources"
rm -rf "${appDir}/Watch"
rm -rf "${appDir}/SC_Info"

## Step 3: 解析 Provisioning Profile 生成 entitlements.plist
cp "$provisionPath" "${appDir}/embedded.mobileprovision"
security cms -D -i "$provisionPath" > "$profilePlist"
/usr/libexec/PlistBuddy -x -c 'Print :Entitlements' "$profilePlist" > "$entitlementsPlist"

origBundleId="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "${appDir}/Info.plist" 2>/dev/null || true)"

## Step 4: 由内向外依次签名：dylib -> framework -> appex -> 主应用
echo "签名 dylib..."
while IFS= read -r dylib; do
  echo "  -> $dylib"
  /usr/bin/codesign -f -s "$cert" --entitlements "$entitlementsPlist" "$dylib"
done < <(find "$appDir" -type f -name "*.dylib" | sort)

echo "签名 Frameworks..."
while IFS= read -r framework; do
  echo "  -> $framework"
  rm -rf "${framework}/_CodeSignature"
  /usr/bin/codesign -f -s "$cert" --entitlements "$entitlementsPlist" "$framework"
done < <(find "$appDir" -type d -name "*.framework" | sort)

echo "签名 PlugIns (.appex)..."
while IFS= read -r appex; do
  echo "  -> $appex"
  rm -rf "${appex}/_CodeSignature"
  if [ -n "$id" ] && [ -n "$origBundleId" ]; then
    appexId="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "${appex}/Info.plist" 2>/dev/null || true)"
    if [[ "$appexId" == "${origBundleId}."* ]]; then
      newAppexId="${id}.${appexId#${origBundleId}.}"
      echo "     更新 appex BundleID: ${appexId} -> ${newAppexId}"
      /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier ${newAppexId}" "${appex}/Info.plist"
    fi
  fi
  # 必须先拷贝 embedded.mobileprovision 再签名
  cp "$provisionPath" "${appex}/embedded.mobileprovision"
  /usr/bin/codesign -f -s "$cert" --entitlements "$entitlementsPlist" "$appex"
done < <(find "$appDir" -type d -name "*.appex" | sort)

## Step 5: 可选修改显示名称与 Bundle ID，再签名主应用
if [ -n "$name" ]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName ${name}" "${appDir}/Info.plist" 2>/dev/null || \
    /usr/libexec/PlistBuddy -c "Add :CFBundleDisplayName string ${name}" "${appDir}/Info.plist"
fi

if [ -n "$id" ]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier ${id}" "${appDir}/Info.plist"
fi

echo "签名主应用..."
/usr/bin/codesign -f -s "$cert" --entitlements "$entitlementsPlist" "$appDir"

echo "校验签名完整性..."
/usr/bin/codesign --verify --deep --strict --verbose=2 "$appDir"

## Step 6: 重新打包 IPA
cd "$resignPath"
rm -f "$outIpa"
zip -q -r "$outIpa" Payload/
echo "保留 PlugIns 重签名的 IPA 已成功打包：${outIpa}"
