#!/bin/sh

usage() {
    printf '用法：%s APP_ID\n' "$0"
    printf 'APP_ID 为应用的 bundle ID，例如 com.example.MyApp。\n'
    printf '运行前请先手动退出对应的 App。\n'
}

if [ "$#" -eq 1 ]; then
    case "$1" in
        -h|--help) usage; exit 0 ;;
    esac
fi

if [ "$#" -ne 1 ] || [ -z "$1" ]; then
    usage >&2
    exit 1
fi

APP_ID="$1"
case "$APP_ID" in
    [!A-Za-z0-9]*|*[!A-Za-z0-9.-]*)
        printf '无效的 APP_ID：%s（须以字母或数字开头，仅允许字母、数字、点和连字符）\n' "$APP_ID" >&2
        exit 1
        ;;
esac

LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

# 先退出 App，避免它在删除后把内存里的数据写回去
printf '请确保已手动退出 %s 对应的 App，避免重置后内存中的数据被写回。\n' "$APP_ID"

# App 没开沙盒，UserDefaults 在 ~/Library/Preferences 里。
# 走 defaults 删除，cfprefsd 的缓存会一起清掉
defaults delete "$APP_ID" 2>/dev/null
rm -rf "$HOME/Library/Caches/$APP_ID" \
       "$HOME/Library/HTTPStorages/$APP_ID" \
       "$HOME/Library/Saved Application State/$APP_ID.savedState"

# 输入监控、辅助功能、自动化等所有授权
tccutil reset All "$APP_ID"

# 同一 bundle ID 的旧构建（改名前的 DerivedData、命令行构建到 /tmp 的副本）
# 也登记在 LaunchServices 里。系统设置的「Quit & Reopen」按 bundle ID 拉起，
# 可能选中旧副本。全部注销，下次 Xcode 运行时会重新登记当前这份。
"$LSREGISTER" -dump | awk -v id="$APP_ID" '
    /^-----/ { path = "" }
    /^path:/ { sub(/^path: */, ""); sub(/ \(0x[0-9a-f]+\)$/, ""); path = $0 }
    /^identifier:/ && $2 == id && path ~ /\.app$/ { print path }
' | sort -u | while IFS= read -r app; do
    "$LSREGISTER" -u "$app"
    if [ -e "$app" ]; then
        echo "已注销：$app（文件还在，旧构建请手动删除，否则 Spotlight 可能把它重新登记）"
    else
        echo "已注销：$app"
    fi
done

echo "已重置 $APP_ID"
