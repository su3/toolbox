#!/usr/bin/env bash

set -euo pipefail

# ============================================================
# Configuration
# ============================================================

APP_ID="${APP_ID:-}"
VERSION="${VERSION:-}"
SCREENSHOTS_DIR="${SCREENSHOTS_DIR:-./screenshots}"

# 1 = 只打印命令，不真正上传
# 0 = 真正上传
DRY_RUN="${DRY_RUN:-0}"

MAX_SCREENSHOTS="${MAX_SCREENSHOTS:-10}"

# 脚本只负责上传：本组新截图在 Apple 端全部变成 UPLOAD_COMPLETE（文件已收到、
# 已提交）就结束 asc，开始下一组，不等 Apple 处理到 COMPLETE。
# 处理结果用 ./check-screenshots.sh 另外检查。

# 单个 set（一个语言 × 一种设备）从开始到全部提交的时间上限，单位秒。
# 超过后结束 asc，按失败处理并重试。0 = 不设上限。
SET_TIMEOUT_SECONDS="${SET_TIMEOUT_SECONDS:-300}"

# 单个 set 最多尝试几次（含第一次）。每次尝试都会 --replace 重新上传。
MAX_ATTEMPTS="${MAX_ATTEMPTS:-3}"

# 每隔多少秒查询一次 Apple 端的状态，状态变化时打印。
POLL_INTERVAL="${POLL_INTERVAL:-5}"
# ============================================================
# Device directory names = asc device types (without APP_)
# asc 自动添加 APP_ 前缀，目录名直接传给 --device-type。
#
# screenshots/
# ├── en-US/
# │   ├── IPHONE_69/
# │   └── IPAD_PRO_3GEN_129/
# └── zh-Hans/
#     ├── IPHONE_69/
#     └── IPAD_PRO_3GEN_129/
# ============================================================

is_supported_device_type() {
    case "$1" in
        APPLE_TV|APPLE_VISION_PRO|DESKTOP|\
        IPAD_105|IPAD_97|IPAD_PRO_129|IPAD_PRO_3GEN_11|IPAD_PRO_3GEN_129|\
        IPHONE_35|IPHONE_40|IPHONE_47|IPHONE_55|IPHONE_58|\
        IPHONE_61|IPHONE_65|IPHONE_67|IPHONE_69|IPHONE_DUO|\
        WATCH_SERIES_10|WATCH_SERIES_3|WATCH_SERIES_4|WATCH_SERIES_7|WATCH_ULTRA)
            return 0
            ;;
        *)
            return 1
            ;;
    esac
}

# ============================================================
# Helpers
# ============================================================

die() {
    echo "ERROR: $*" >&2
    exit 1
}

log() {
    echo
    echo "==> $*"
}

require_command() {
    command -v "$1" >/dev/null 2>&1 || \
        die "Missing required command: $1"
}

stop_script() {
    printf '\n%s\n' 'Interrupted. Stopping script.' >&2
    exit "$1"
}

RECEIPT_FILE=""
ASC_PID=""
LAST_ARTIFACT=""

# asc 收到 INT/TERM 时会删除还没处理完的截图；提交完成后要用 KILL 结束它，
# 保留已提交的截图。上传锁由系统在进程退出时释放。
stop_asc() {
    local signal="${1:-TERM}"

    if [[ -n "$ASC_PID" ]]; then
        kill "-$signal" "$ASC_PID" 2>/dev/null || true
        wait "$ASC_PID" 2>/dev/null || true
        ASC_PID=""
    fi
}

cleanup() {
    stop_asc
    if [[ -n "$RECEIPT_FILE" ]]; then
        rm -f "$RECEIPT_FILE"
    fi
}

# Ctrl+C 终止整个脚本，不再处理后续设备或语言目录。
trap 'stop_script 130' INT
trap 'stop_script 143' TERM
trap cleanup EXIT

# 输出这个 set 在 Apple 端的快照：{"setId": "...", "shots": [{id, file, state}]}。
# 查询失败时不输出任何内容。
set_snapshot() {
    local localization_id="$1"
    local display_type="APP_$2"

    asc screenshots list \
        --version-localization "$localization_id" \
        --output json 2>/dev/null |
        jq -c --arg type "$display_type" '
            [.sets[]? | select(.set.attributes.screenshotDisplayType == $type)]
            | first
            | {
                setId: (.set.id // ""),
                shots: [
                    (.screenshots // [])[]
                    | {
                        id,
                        file: .attributes.fileName,
                        state: (.attributes.assetDeliveryState.state // "?")
                    }
                ]
            }
        ' 2>/dev/null || true
}

# 这次上传新建的截图都已提交（UPLOAD_COMPLETE 或 COMPLETE），且旧截图已被
# --replace 删掉时，输出 committed。
# 只看本次新建的 ID：--replace 删除旧截图之前，旧截图同样是 COMPLETE。
commit_verdict() {
    jq -r --argjson old "$2" --argjson n "$3" '
        [.shots[] | .id as $id | select(any($old[]; . == $id))] as $old_left
        | [.shots[] | .id as $id | select(any($old[]; . == $id) | not)] as $new
        | [$new[] | select(.state == "UPLOAD_COMPLETE" or .state == "COMPLETE")] as $done
        | if ($old_left | length) == 0 and ($done | length) >= $n
          then "committed" else "waiting" end
    ' <<<"$1"
}

describe_snapshot() {
    jq -r --argjson old "$2" '
        [.shots[] | .id as $id | select(any($old[]; . == $id))] as $old_left
        | [.shots[] | .id as $id | select(any($old[]; . == $id) | not)] as $new
        | ($new | map("\(.file)=\(.state)") | join(" ")) as $states
        | if ($old_left | length) > 0
          then "deleting \($old_left | length) old screenshot(s)"
               + (if $states == "" then "" else ", new: \($states)" end)
          else (if $states == "" then "waiting for first upload" else $states end)
          end
    ' <<<"$1"
}

# asc 按文件名顺序预留截图，通常顺序已经正确；提前结束 asc 会跳过它最后的
# 排序步骤，所以顺序不对时在这里补一次。
fix_order() {
    local snapshot set_id ids

    snapshot="$(set_snapshot "$1" "$2")"
    [[ -n "$snapshot" ]] || return 0

    read -r set_id ids < <(
        jq -r '
            (.shots | map(.file)) as $files
            | if $files == ($files | sort) then empty
              else "\(.setId) \(.shots | sort_by(.file) | map(.id) | join(","))"
              end
        ' <<<"$snapshot"
    ) || return 0

    echo "    Reordering screenshots by file name"
    asc screenshots reorder --set-id "$set_id" --ids "$ids" >/dev/null || \
        echo "WARNING: reorder failed; check the order in App Store Connect" >&2
}

# 返回值：0 = 全部已提交；124 = 超时；其他 = asc 的退出码。
run_upload() {
    local localization_id="$1"
    local path="$2"
    local device_type="$3"
    local expected="$4"
    local status=0
    local started="$SECONDS"
    local old_ids="" snapshot="" verdict="" progress="" last_progress=""
    local committed=0 timed_out=0 try

    local cmd=(
        asc screenshots upload
        --version-localization "$localization_id"
        --path "$path"
        --device-type "$device_type"
        --replace
        --confirm
        --max-screenshots "$MAX_SCREENSHOTS"
    )

    if [[ "$DRY_RUN" == "1" ]]; then
        printf 'DRY RUN: '
        printf '%q ' "${cmd[@]}"
        echo
        return 0
    fi

    LAST_ARTIFACT=""

    for try in 1 2 3; do
        snapshot="$(set_snapshot "$localization_id" "$device_type")"
        if [[ -n "$snapshot" ]]; then
            old_ids="$(jq -c '[.shots[].id]' <<<"$snapshot")"
            break
        fi
        sleep 2
    done
    if [[ -z "$old_ids" ]]; then
        echo "WARNING: could not read the current screenshot set; waiting for asc to finish processing instead" >&2
    fi

    # 放到后台运行，脚本才能在提交完成后结束它，不用等 Apple 处理完。
    "${cmd[@]}" >"$RECEIPT_FILE" &
    ASC_PID=$!

    while kill -0 "$ASC_PID" 2>/dev/null; do
        sleep "$POLL_INTERVAL"
        kill -0 "$ASC_PID" 2>/dev/null || break

        if [[ -n "$old_ids" ]]; then
            snapshot="$(set_snapshot "$localization_id" "$device_type")"
            if [[ -n "$snapshot" ]]; then
                progress="$(describe_snapshot "$snapshot" "$old_ids")"
                if [[ "$progress" != "$last_progress" ]]; then
                    printf '    [%s] %3ss  %s\n' "$(date +%T)" "$((SECONDS - started))" "$progress"
                    last_progress="$progress"
                fi
                verdict="$(commit_verdict "$snapshot" "$old_ids" "$expected")"
                if [[ "$verdict" == "committed" ]]; then
                    committed=1
                    break
                fi
            fi
        fi

        if [[ "$SET_TIMEOUT_SECONDS" -gt 0 && $((SECONDS - started)) -ge "$SET_TIMEOUT_SECONDS" ]]; then
            timed_out=1
            break
        fi
    done

    if [[ "$committed" -eq 1 ]]; then
        stop_asc KILL
    elif [[ "$timed_out" -eq 1 ]]; then
        stop_asc TERM
    else
        wait "$ASC_PID" || status=$?
        ASC_PID=""
    fi

    # asc 可能在提交完成后、等待处理时才失败，这种情况也算上传成功。
    if [[ "$committed" -eq 0 && "$status" -ne 0 && -n "$old_ids" ]]; then
        snapshot="$(set_snapshot "$localization_id" "$device_type")"
        if [[ -n "$snapshot" && "$(commit_verdict "$snapshot" "$old_ids" "$expected")" == "committed" ]]; then
            committed=1
        fi
    fi

    if [[ "$committed" -eq 1 ]]; then
        echo "    Committed $expected screenshot(s) in $((SECONDS - started))s; Apple keeps processing them in the background."
        fix_order "$localization_id" "$device_type"
        return 0
    fi

    if [[ "$status" -eq 0 && "$timed_out" -eq 0 ]]; then
        echo "    Uploaded and processed in $((SECONDS - started))s."
        return 0
    fi

    if [[ -s "$RECEIPT_FILE" ]]; then
        cat "$RECEIPT_FILE"
        LAST_ARTIFACT="$(jq -r '.failureArtifactPath // empty' "$RECEIPT_FILE" 2>/dev/null || true)"
    fi
    if [[ "$timed_out" -eq 1 ]]; then
        echo "ERROR: screenshots were not committed within ${SET_TIMEOUT_SECONDS}s" >&2
        return 124
    fi
    return "$status"
}

# 上传一个 set，失败后最多尝试 MAX_ATTEMPTS 次，每次都是全新的 --replace 上传。
upload_set() {
    local localization_id="$1"
    local path="$2"
    local device_type="$3"
    local expected="$4"
    local attempt=1
    local status started

    while :; do
        started="$SECONDS"
        status=0
        run_upload "$localization_id" "$path" "$device_type" "$expected" || status=$?

        if [[ "$status" -eq 0 ]]; then
            return 0
        fi

        echo "ERROR: upload attempt $attempt/$MAX_ATTEMPTS failed after $((SECONDS - started))s (exit $status): $path" >&2

        # 用法错误（2）和认证错误（3）重试也不会成功。
        if [[ "$status" -eq 2 || "$status" -eq 3 || "$attempt" -ge "$MAX_ATTEMPTS" ]]; then
            return 1
        fi

        attempt=$((attempt + 1))
        echo "Retrying with a fresh upload ($attempt/$MAX_ATTEMPTS)"
    done
}
# ============================================================
# Validation
# ============================================================

require_command asc
require_command jq

[[ -n "$APP_ID" ]] || die "APP_ID is required"
[[ -n "$VERSION" ]] || die "VERSION is required"

[[ -d "$SCREENSHOTS_DIR" ]] || \
    die "Screenshots directory not found: $SCREENSHOTS_DIR"

for setting in MAX_SCREENSHOTS SET_TIMEOUT_SECONDS MAX_ATTEMPTS POLL_INTERVAL; do
    [[ "${!setting}" =~ ^[0-9]+$ ]] || \
        die "$setting must be a non-negative integer, got '${!setting}'"
done
[[ "$MAX_ATTEMPTS" -ge 1 ]] || die "MAX_ATTEMPTS must be at least 1"
[[ "$POLL_INTERVAL" -ge 1 ]] || die "POLL_INTERVAL must be at least 1"

RECEIPT_FILE="$(mktemp "${TMPDIR:-/tmp}/upload-screenshots.XXXXXX")"

# 只删除截图目录树中的 .DS_Store，保留图片和其他文件。
# DRY_RUN 模式只打印删除命令，不修改文件。
log "Removing .DS_Store files"
if [[ "$DRY_RUN" == "1" ]]; then
    printf 'DRY RUN: '
    printf '%q ' find "$SCREENSHOTS_DIR" -type f -name '.DS_Store' -delete
    echo
else
    find "$SCREENSHOTS_DIR" -type f -name '.DS_Store' -print -delete
fi

# ============================================================
# Resolve App Store version ID
# ============================================================

log "Finding App Store version: $VERSION"

VERSIONS_JSON="$(
    asc versions list \
        --app "$APP_ID" \
        --output json
)"

VERSION_ID="$(
    printf '%s' "$VERSIONS_JSON" |
        jq -r \
            --arg version "$VERSION" \
            '
            .data[]
            | select(.attributes.versionString == $version)
            | .id
            ' |
        head -n 1
)"

[[ -n "$VERSION_ID" && "$VERSION_ID" != "null" ]] || {
    echo "$VERSIONS_JSON" | jq .
    die "Could not find version '$VERSION' for app '$APP_ID'"
}

echo "Version ID: $VERSION_ID"

# ============================================================
# Fetch ALL localizations once
#
# 不需要针对每个 locale 分别调用 ASC。
# ============================================================

log "Fetching version localizations"

LOCALIZATIONS_JSON="$(
    asc localizations list \
        --version "$VERSION_ID" \
        --output json
)"

# ============================================================
# Walk:
#
# screenshots/<language_code>/<device_type>/
#
# Example:
#
# screenshots/en-US/IPHONE_69/
# screenshots/en-US/IPAD_PRO_3GEN_129/
# screenshots/zh-Hans/IPHONE_69/
# screenshots/zh-Hans/IPAD_PRO_3GEN_129/
# ============================================================

uploaded=0
skipped=0
failed=0
failed_sets=()

for locale_dir in "$SCREENSHOTS_DIR"/*; do
    [[ -d "$locale_dir" ]] || continue

    locale="$(basename "$locale_dir")"

    localization_id="$(
        printf '%s' "$LOCALIZATIONS_JSON" |
            jq -r \
                --arg locale "$locale" \
                '
                .data[]
                | select(.attributes.locale == $locale)
                | .id
                ' |
            head -n 1
    )"

    if [[ -z "$localization_id" || "$localization_id" == "null" ]]; then
        echo
        echo "WARNING: locale '$locale' does not exist in App Store Connect."
        echo "         Skipping: $locale_dir"
        ((skipped+=1))
        continue
    fi

    echo
    echo "------------------------------------------------------------"
    echo "Locale:          $locale"
    echo "Localization ID: $localization_id"
    echo "------------------------------------------------------------"

    for device_dir in "$locale_dir"/*; do
        [[ -d "$device_dir" ]] || continue

        device_type="$(basename "$device_dir")"

        if ! is_supported_device_type "$device_type"; then
            echo "WARNING: unsupported device directory '$device_type' (use a device type without APP_)"
            echo "         Skipping: $device_dir"
            ((skipped+=1))
            continue
        fi

        # 仅用于数量统计和跳过空目录；asc 直接读取整个设备目录。
        screenshots=()
        while IFS= read -r -d '' screenshot; do
            screenshots+=("$screenshot")
        done < <(
            find "$device_dir" -maxdepth 1 -type f ! -name '.*' \
                \( \
                    -iname '*.png' \
                    -o -iname '*.jpg' \
                    -o -iname '*.jpeg' \
                \) \
                -print0
        )

        screenshot_count="${#screenshots[@]}"
        if [[ "$screenshot_count" -eq 0 ]]; then
            echo "SKIP: no screenshots: $device_dir"
            ((skipped+=1))
            continue
        fi

        # asc 用 --max-screenshots 只上传排序后的前 N 张。
        expected_count="$screenshot_count"
        if [[ "$MAX_SCREENSHOTS" -gt 0 && "$expected_count" -gt "$MAX_SCREENSHOTS" ]]; then
            expected_count="$MAX_SCREENSHOTS"
        fi

        echo
        echo "Uploading:"
        echo "  locale:      $locale"
        echo "  device type: $device_type"
        echo "  screenshots: $screenshot_count"
        echo "  path:        $device_dir"

        if upload_set \
            "$localization_id" \
            "$device_dir" \
            "$device_type" \
            "$expected_count"
        then
            ((uploaded+=1))
        else
            echo "ERROR: upload failed: $device_dir" >&2
            failed_sets+=("$locale/$device_type${LAST_ARTIFACT:+  (resume: asc screenshots upload --resume $LAST_ARTIFACT)}")
            ((failed+=1))
        fi
    done
done

# ============================================================
# Result
# ============================================================

echo
echo "============================================================"
echo "Finished"
echo "============================================================"
echo "Uploaded sets: $uploaded"
echo "Skipped sets:  $skipped"
echo "Failed sets:   $failed"

if [[ "$DRY_RUN" != "1" && "$uploaded" -gt 0 ]]; then
    echo
    echo "Apple is still processing the uploaded screenshots. Check them with:"
    printf '  APP_ID=%q VERSION=%q ./check-screenshots.sh\n' "$APP_ID" "$VERSION"
fi

if [[ "$failed" -gt 0 ]]; then
    echo
    echo "Sets that still failed after $MAX_ATTEMPTS attempt(s):"
    for failed_set in "${failed_sets[@]}"; do
        echo "  - $failed_set"
    done
    exit 1
fi
