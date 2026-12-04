#!/usr/bin/env bash
#
# weather-dashboard.sh
# Fetches current weather from Open-Meteo (no API key needed), rewrites a
# Markdown dashboard (README.md) plus a history log, then commits and pushes.
#
# Usage:   ./weather-dashboard.sh
# Config:  set the variables below, or override them in the environment, e.g.
#          LAT=40.71 LON=-74.01 LOCATION_NAME="New York, NY" ./weather-dashboard.sh
#
# Requires: curl, jq, git. REPO_DIR must be a clone of your GitHub repo with
# push access already set up (SSH key or credential helper).

set -euo pipefail
LAT=47.61 LON=-122.33 LOCATION_NAME="Seattle, WA"
REPO_DIR=./

# ----------------------------- configuration -----------------------------
REPO_DIR="${REPO_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"  # git repo to commit into
LAT="${LAT:-37.7749}"
LON="${LON:--122.4194}"
LOCATION_NAME="${LOCATION_NAME:-San Francisco, CA}"
UNITS="${UNITS:-imperial}"            # imperial | metric
DASHBOARD_FILE="${DASHBOARD_FILE:-README.md}"
HISTORY_FILE="${HISTORY_FILE:-history.csv}"
HISTORY_ROWS="${HISTORY_ROWS:-24}"    # readings shown on the dashboard
REMOTE="${REMOTE:-origin}"
BRANCH="${BRANCH:-}"                  # empty = current branch
# -------------------------------------------------------------------------

log() { printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }

for cmd in curl jq git; do
  command -v "$cmd" >/dev/null 2>&1 || die "'$cmd' is required but not installed"
done

cd "$REPO_DIR" || die "cannot cd to $REPO_DIR"
git rev-parse --is-inside-work-tree >/dev/null 2>&1 || die "$REPO_DIR is not a git repository"
[[ -n "$BRANCH" ]] || BRANCH="$(git symbolic-ref --short HEAD 2>/dev/null)" \
  || die "detached HEAD; check out a branch or set BRANCH"   # symbolic-ref also works in a brand-new empty repo

case "$UNITS" in
  imperial) unit_q="temperature_unit=fahrenheit&wind_speed_unit=mph&precipitation_unit=inch"
            T="°F"; W="mph"; P="in" ;;
  metric)   unit_q="temperature_unit=celsius&wind_speed_unit=kmh&precipitation_unit=mm"
            T="°C"; W="km/h"; P="mm" ;;
  *) die "UNITS must be 'imperial' or 'metric'" ;;
esac

# ------------------------------ fetch weather -----------------------------
fields="temperature_2m,apparent_temperature,relative_humidity_2m,precipitation,weather_code,cloud_cover,pressure_msl,wind_speed_10m,wind_direction_10m,wind_gusts_10m,is_day"
url="https://api.open-meteo.com/v1/forecast?latitude=${LAT}&longitude=${LON}&current=${fields}&timezone=auto&${unit_q}"

json="$(curl -fsS --retry 3 --retry-delay 5 --max-time 30 "$url")" || die "weather request failed"
jq -e '.current' >/dev/null 2>&1 <<<"$json" || die "unexpected API response: ${json:0:200}"

get() { jq -r ".current.$1" <<<"$json"; }
obs_time="$(get time | tr 'T' ' ')"
tz="$(jq -r '.timezone_abbreviation // .timezone' <<<"$json")"
temp="$(get temperature_2m)"
feels="$(get apparent_temperature)"
humidity="$(get relative_humidity_2m)"
precip="$(get precipitation)"
code="$(get weather_code)"
cloud="$(get cloud_cover)"
pressure="$(get pressure_msl)"
wind="$(get wind_speed_10m)"
wind_deg="$(jq -r '.current.wind_direction_10m | round' <<<"$json")"
gusts="$(get wind_gusts_10m)"
is_day="$(get is_day)"

# WMO weather code -> icon + description
case "$code" in
  0)        if [[ "$is_day" == 1 ]]; then icon="☀️"; else icon="🌙"; fi; desc="Clear sky" ;;
  1)        icon="🌤️"; desc="Mainly clear" ;;
  2)        icon="⛅"; desc="Partly cloudy" ;;
  3)        icon="☁️"; desc="Overcast" ;;
  45|48)    icon="🌫️"; desc="Fog" ;;
  51|53|55) icon="🌦️"; desc="Drizzle" ;;
  56|57)    icon="🌧️"; desc="Freezing drizzle" ;;
  61)       icon="🌧️"; desc="Light rain" ;;
  63)       icon="🌧️"; desc="Rain" ;;
  65)       icon="🌧️"; desc="Heavy rain" ;;
  66|67)    icon="🌧️"; desc="Freezing rain" ;;
  71)       icon="🌨️"; desc="Light snow" ;;
  73)       icon="🌨️"; desc="Snow" ;;
  75)       icon="❄️"; desc="Heavy snow" ;;
  77)       icon="🌨️"; desc="Snow grains" ;;
  80|81|82) icon="🌦️"; desc="Rain showers" ;;
  85|86)    icon="🌨️"; desc="Snow showers" ;;
  95)       icon="⛈️"; desc="Thunderstorm" ;;
  96|99)    icon="⛈️"; desc="Thunderstorm with hail" ;;
  *)        icon="❔"; desc="Unknown (code $code)" ;;
esac

compass=(N NNE NE ENE E ESE SE SSE S SSW SW WSW W WNW NW NNW)
wind_dir="${compass[$(( (wind_deg * 100 + 1125) / 2250 % 16 ))]}"

# --------------------------- sync, then write files ------------------------
# Pull first so pushes don't get rejected if the repo changed elsewhere.
if git ls-remote --exit-code --heads "$REMOTE" "$BRANCH" >/dev/null 2>&1; then
  git pull --quiet --rebase --autostash "$REMOTE" "$BRANCH" || die "git pull failed"
fi

[[ -f "$HISTORY_FILE" ]] || echo "time,temp,feels_like,humidity,wind,wind_dir,precip,conditions" > "$HISTORY_FILE"
# Skip the append if the API hasn't published a new observation yet.
if ! grep -q "^${obs_time}," "$HISTORY_FILE"; then
  echo "${obs_time},${temp},${feels},${humidity},${wind},${wind_dir},${precip},${icon} ${desc}" >> "$HISTORY_FILE"
fi

{
  cat <<EOF
# ${icon} Weather Dashboard — ${LOCATION_NAME}

## ${temp}${T} · ${desc}

| | |
|---|---|
| 🌡️ **Temperature** | ${temp}${T} (feels like ${feels}${T}) |
| 💧 **Humidity** | ${humidity}% |
| 💨 **Wind** | ${wind} ${W} ${wind_dir} (gusts ${gusts} ${W}) |
| 🌧️ **Precipitation** | ${precip} ${P} |
| ☁️ **Cloud cover** | ${cloud}% |
| 🧭 **Pressure** | ${pressure} hPa |

**Observed:** ${obs_time} ${tz} · **Dashboard updated:** $(date -u '+%Y-%m-%d %H:%M UTC')

## Recent readings

| Time (${tz}) | Conditions | Temp | Feels like | Humidity | Wind | Precip |
|---|---|---|---|---|---|---|
EOF
  tail -n +2 "$HISTORY_FILE" | tail -n "$HISTORY_ROWS" | tac |
    awk -F, -v T="$T" -v W="$W" -v P="$P" \
      '{ printf "| %s | %s | %s%s | %s%s | %s%% | %s %s %s | %s %s |\n", $1, $8, $2, T, $3, T, $4, $5, W, $6, $7, P }'
  cat <<EOF

<sub>Location: ${LAT}, ${LON} · Data: [Open-Meteo](https://open-meteo.com/) · Full log: [${HISTORY_FILE}](${HISTORY_FILE})</sub>
EOF
} > "$DASHBOARD_FILE"

# ------------------------------ commit and push ----------------------------
git add -- "$DASHBOARD_FILE" "$HISTORY_FILE"
if git diff --cached --quiet; then
  log "no changes to commit"
  exit 0
fi

git commit --quiet -m "Weather update: ${temp}${T}, ${desc} (${obs_time} ${tz})"
git push --quiet "$REMOTE" "HEAD:${BRANCH}" || die "git push failed"
log "pushed: ${temp}${T}, ${desc} at ${obs_time} ${tz}"
