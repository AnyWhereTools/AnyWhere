#!/bin/zsh
set -eu
request=$(/usr/bin/plutil -extract input raw -o - "$ANYWHERE_REQUEST_FILE")
case "$request" in
  view/<->/<->)
    unset ANYWHERE_CONFIG_TOKEN
    exec /usr/bin/open "https://www.tapd.cn/tapd_fe/${${request#view/}%/*}/bug/detail/${request##*/}"
    ;;
  users/info|workspaces/user_participant_projects\?*|user_oauth/get_user_todo_bug\?*|comments\?*|bug_changes\?*|bugs\?*) ;;
  *) exit 2 ;;
esac
[[ "$request" != *[[:space:]]* && "$request" != *'#'* ]] || exit 2
token=$ANYWHERE_CONFIG_TOKEN
unset ANYWHERE_CONFIG_TOKEN
[[ -n "$token" && "$token" != *[[:cntrl:]]* ]] || exit 2
# Send the bearer header on stdin. Never follow redirects or load user curl options.
print -r -- "Authorization: Bearer $token" | /usr/bin/curl -q -gsS --proto '=https' \
  --connect-timeout 4 --max-time 8 --header @- --write-out $'\n%{http_code}' \
  "https://api.tapd.cn/$request"
