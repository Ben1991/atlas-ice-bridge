#!/usr/bin/env bash
# Token setup shared by the installer and its mocked shell tests.

show_token_prompt() {
  printf '%s' "$1" >/dev/tty
}

read_token_choice() {
  local variable_name="$1"
  IFS= read -r "$variable_name" </dev/tty
}

configure_atlas_token() {
  local generated_token generate_default=false generate_answer

  if [[ "$yes_mode" != true ]] && command -v atlas-ice >/dev/null 2>&1; then
    if [[ -z "$atlas_token" ]]; then
      generate_default=true
      printf 'No ATLAS read-only token is configured. The installer can generate one here.\n'
    else
      printf 'A stored ATLAS token was found. Generating a new one will replace it and stop the old token from working.\n'
    fi
    if [[ "$generate_default" == true ]]; then
      show_token_prompt 'Generate a token now with atlas-ice token new? [Y/n]: '
    else
      show_token_prompt 'Generate and replace the stored token now with atlas-ice token new? [y/N]: '
    fi
    read_token_choice generate_answer || die 'Could not read the token setup choice.'
    if [[ "$generate_default" == true && -z "$generate_answer" ]]; then
      generate_answer=y
    fi
    if [[ "$generate_answer" =~ ^[Yy]([Ee][Ss])?$ ]]; then
      printf 'Generating the ATLAS read-only token locally and capturing it for the Bridge...\n'
      if generated_token="$(atlas-ice token new)"; then
        [[ "$generated_token" =~ ^[a-f0-9]{64}$ ]] || die 'ATLAS//ICE generated a token, but the installer could not safely read its output. Run sudo atlas-ice token new manually and rerun setup.'
        atlas_token="$generated_token"
        unset generated_token
        printf 'Token generated and captured. The token itself was not printed.\n'
      else
        die 'Could not generate the ATLAS token. Check ATLAS//ICE and rerun setup.'
      fi
    else
      ask_secret atlas_token 'ATLAS read-only token from ATLAS//ICE' "$atlas_token"
    fi
  else
    ask_secret atlas_token 'ATLAS read-only token from ATLAS//ICE' "$atlas_token"
  fi

  while [[ -z "$atlas_token" ]]; do
    printf 'WARNING: No ATLAS read-only token was entered. The API check was not sent.\n' >&2
    [[ "$yes_mode" != true ]] || die 'A token is required with --yes. Set ATLAS_READ_ONLY_TOKEN or configure it interactively.'
    ask_secret atlas_token 'ATLAS read-only token from ATLAS//ICE' "$atlas_token"
  done
  [[ "$atlas_token" =~ ^[A-Za-z0-9._~+/=-]{32,4096}$ ]] || die 'Enter the scoped ATLAS read-only token (32-4096 safe token characters). Do not use the dashboard password.'
}
