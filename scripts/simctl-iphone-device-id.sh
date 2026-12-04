#!/bin/sh

set -eu

device_name="iPhone 17 Pro Max"
minimum_os="26.0"

device_id="$(xcrun simctl list devices available | awk -v minimum_os="$minimum_os" -v want="$device_name" '
function version_gte(current, minimum) {
  split(current, current_parts, ".")
  split(minimum, minimum_parts, ".")

  for (part = 1; part <= 3; part++) {
    if ((current_parts[part] + 0) > (minimum_parts[part] + 0)) {
      return 1
    }

    if ((current_parts[part] + 0) < (minimum_parts[part] + 0)) {
      return 0
    }
  }

  return 1
}

function version_gt(current, candidate) {
  if (candidate == "") {
    return 1
  }

  split(current, current_parts, ".")
  split(candidate, candidate_parts, ".")

  for (part = 1; part <= 3; part++) {
    if ((current_parts[part] + 0) > (candidate_parts[part] + 0)) {
      return 1
    }

    if ((current_parts[part] + 0) < (candidate_parts[part] + 0)) {
      return 0
    }
  }

  return 0
}

/^-- iOS / {
  current_os = $3
  sub(/ --$/, "", current_os)
  next
}

{
  if (current_os == "" || !version_gte(current_os, minimum_os)) {
    next
  }

  line = $0
  sub(/^[[:space:]]+/, "", line)
  if (index(line, want " (") != 1) {
    next
  }

  if (match($0, /\(([0-9A-F-]+)\)/)) {
    if (version_gt(current_os, best_os)) {
      found = 1
      best_os = current_os
      best_id = substr($0, RSTART + 1, RLENGTH - 2)
    }
  }
}

END {
  if (found) {
    print best_id
    exit 0
  }

  exit 1
}
')" || {
  echo "No available \"$device_name\" simulator on iOS $minimum_os or newer." >&2
  echo "Baselines are pinned to this device: create it in Xcode, or run 'mise run download-ios-platform'." >&2
  exit 1
}

printf '%s\n' "$device_id"
