# Session-only Bash/Zsh hook shared by automatic setup and troubleshooting.
_ghosttycn_report_pwd() {
  local ghosttycn_exit_status=$?
  _ghosttycn_emit_title
  return "$ghosttycn_exit_status"
}
_ghosttycn_emit_title() {
  local encoded suffix= name=${1-}
  encoded=$(printf '%s' "${PWD#/}" | od -An -v -tx1 | tr -d ' \n' | sed 's/../%&/g')
  [ "${PWD%/}" != "${HOME%/}" ] || suffix='?home=1'
  name=${name%%[[:space:]]*}
  name=${name##*/}
  case "$name" in
    ''|*[!abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._+-]*) ;;
    *)
      if [ "${#name}" -le 80 ]; then
        [ -z "$suffix" ] && suffix='?' || suffix="$suffix&"
        suffix="${suffix}command=$name"
      fi
      ;;
  esac
  printf '\033]7;file://ghosttycn-remote.invalid/%s%s\007' "$encoded" "$suffix"
}
_ghosttycn_preexec() {
  _ghosttycn_emit_title "${1-}"
}
if [ -n "${BASH_VERSION-}" ]; then
  if [[ $(declare -p PROMPT_COMMAND 2>/dev/null) == "declare -a"* ]]; then
    [[ " ${PROMPT_COMMAND[*]} " == *" _ghosttycn_report_pwd "* ]] || PROMPT_COMMAND+=(_ghosttycn_report_pwd)
  elif [[ ${PROMPT_COMMAND-} != *"_ghosttycn_report_pwd"* ]]; then
    PROMPT_COMMAND="${PROMPT_COMMAND-}"$'\n''_ghosttycn_report_pwd'
  fi
  # Use the installed Bash preexec integration when available. Do not replace
  # a user DEBUG trap or infer a command from terminal output.
  if declare -p preexec_functions >/dev/null 2>&1; then
    [[ " ${preexec_functions[*]} " == *" _ghosttycn_preexec "* ]] || preexec_functions+=(_ghosttycn_preexec)
  fi
elif [ -n "${ZSH_VERSION-}" ]; then
  typeset -ga precmd_functions preexec_functions
  (( ${precmd_functions[(Ie)_ghosttycn_report_pwd]} )) || precmd_functions+=(_ghosttycn_report_pwd)
  (( ${preexec_functions[(Ie)_ghosttycn_preexec]} )) || preexec_functions+=(_ghosttycn_preexec)
fi
_ghosttycn_report_pwd
