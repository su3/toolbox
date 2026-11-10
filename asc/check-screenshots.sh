#!/usr/bin/env bash

set -euo pipefail

# ============================================================
# 检查一个 App Store 版本下所有截图的处理状态。
#
# upload-screenshots.sh 只等到截图提交（UPLOAD_COMPLETE）；Apple 之后在后台
# 处理，完成后变成 COMPLETE，处理失败则变成 FAILED。
#
# 用法：
#   APP_ID=123 VERSION=1.0.0 ./check-screenshots.sh
#   APP_ID=123 VERSION=1.0.0 WATCH_INTERVAL=60 ./check-screenshots.sh
#
# 退出码：0 = 全部 COMPLETE；1 = 有 FAILED 或查询出错；2 = 仍在处理中。
# ============================================================

APP_ID="${APP_ID:-}"
VERSION="${VERSION:-}"

# 大于 0 时每隔这么多秒重新检查，直到没有处理中的截图。0 = 只检查一次。
WATCH_INTERVAL="${WATCH_INTERVAL:-0}"

die() {
    echo "ERROR: $*" >&2
    exit 1
}

command -v asc >/dev/null 2>&1 || die "Missing required command: asc"
command -v jq >/dev/null 2>&1 || die "Missing required command: jq"

[[ -n "$APP_ID" ]] || die "APP_ID is required"
[[ -n "$VERSION" ]] || die "VERSION is required"
[[ "$WATCH_INTERVAL" =~ ^[0-9]+$ ]] || \
    die "WATCH_INTERVAL must be a non-negative integer, got '$WATCH_INTERVAL'"

trap 'printf "\nInterrupted.\n" >&2; exit 130' INT

VERSION_ID="$(
    asc versions list --app "$APP_ID" --output json |
        jq -r --arg version "$VERSION" '
            .data[] | select(.attributes.versionString == $version) | .id
        ' |
        head -n 1
)"
[[ -n "$VERSION_ID" && "$VERSION_ID" != "null" ]] || \
    die "Could not find version '$VERSION' for app '$APP_ID'"

# 每行：locale<TAB>localization ID
LOCALIZATIONS="$(
    asc localizations list --version "$VERSION_ID" --output json |
        jq -r '.data[] | "\(.attributes.locale)\t\(.id)"' |
        sort
)"
[[ -n "$LOCALIZATIONS" ]] || die "Version '$VERSION' has no localizations"

# 打印一轮检查结果，并在最后一行输出 "complete failed processing errors" 计数。
check_once() {
    local locale localization_id json
    local complete=0 failed=0 processing=0 errors=0
    local counts c f p

    while IFS=$'\t' read -r locale localization_id; do
        if ! json="$(asc screenshots list --version-localization "$localization_id" --output json 2>/dev/null)"; then
            printf '  %-8s  ERROR: could not list screenshots\n' "$locale"
            errors=$((errors + 1))
            continue
        fi

        jq -r --arg locale "$locale" '
            if ([.sets[]?] | length) == 0 then
                "  \($locale | .[0:8] | . + " " * (8 - length))  no screenshots"
            else
                .sets[]
                | (.set.attributes.screenshotDisplayType) as $type
                | [.screenshots[]? | {
                    file: .attributes.fileName,
                    state: (.attributes.assetDeliveryState.state // "?"),
                    errors: ([.attributes.assetDeliveryState.errors[]? | .code // .description] | join(", "))
                  }] as $shots
                | ([$shots[] | select(.state == "COMPLETE")] | length) as $done
                | ([$shots[] | select(.state != "COMPLETE" and .state != "FAILED")] | map(.file)) as $busy
                | ([$shots[] | select(.state == "FAILED")] | map("\(.file) (\(.errors))")) as $bad
                | "  \($locale | .[0:8] | . + " " * (8 - length))  \($type)  \($done)/\($shots | length) COMPLETE"
                  + (if ($busy | length) > 0 then "  processing: \($busy | join(" "))" else "" end)
                  + (if ($bad | length) > 0 then "  FAILED: \($bad | join("; "))" else "" end)
            end
        ' <<<"$json"

        counts="$(
            jq -r '
                [.sets[]?.screenshots[]? | .attributes.assetDeliveryState.state // "?"]
                | "\(map(select(. == "COMPLETE")) | length) \(map(select(. == "FAILED")) | length) \(map(select(. != "COMPLETE" and . != "FAILED")) | length)"
            ' <<<"$json"
        )"
        read -r c f p <<<"$counts"
        complete=$((complete + c))
        failed=$((failed + f))
        processing=$((processing + p))
    done <<<"$LOCALIZATIONS"

    echo "$complete $failed $processing $errors"
}

while :; do
    echo
    echo "==> Screenshot processing state for version $VERSION ($(date +%T))"

    output="$(check_once)"
    sed '$d' <<<"$output"
    read -r complete failed processing errors < <(tail -n 1 <<<"$output")

    echo
    echo "COMPLETE: $complete   processing: $processing   FAILED: $failed   errors: $errors"

    if [[ "$failed" -gt 0 || "$errors" -gt 0 ]]; then
        exit 1
    fi
    if [[ "$processing" -eq 0 ]]; then
        echo "All screenshots are processed."
        exit 0
    fi
    if [[ "$WATCH_INTERVAL" -eq 0 ]]; then
        exit 2
    fi
    sleep "$WATCH_INTERVAL"
done
