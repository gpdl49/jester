# Sourced by the ci_pre_xcodebuild.sh and ci_post_xcodebuild.sh scripts.
# Sets team_id to the Apple team ID: CI_TEAM_ID, else the one in CI_BUILD_URL,
# else Jester's team. Xcode Cloud has run an archive without a usable
# CI_TEAM_ID. Team IDs are not secrets.
resolve_team_id() {
  local raw="${CI_TEAM_ID:-}"
  if [[ "$raw" =~ '^[[:space:]]*([A-Z0-9]{10})[[:space:]]*$' ]]; then
    team_id=$match[1]
  elif [[ "${CI_BUILD_URL:-}" =~ '^https://appstoreconnect\.apple\.com/teams/([A-Z0-9]{10})/' ]]; then
    team_id=$match[1]
  else
    team_id=2J2LYH5QBS
  fi
  print -r -- "CI_TEAM_ID=${(qqqq)raw}; using Apple team $team_id."
}
