# Line tracer for zsh scripts, used only by scripts/coverage.sh.
#
# coverage.sh points ZDOTDIR at a throwaway folder whose .zshenv sources this
# file, so every zsh the bats suite starts (the scripts under test, `zsh -c`
# wrappers, sourced libraries) loads it. It installs a DEBUG trap that
# appends "<file>:<line>" to $RA_COV_TRACE before each command runs. Nothing
# happens unless RA_COV_TRACE is set, so a normal run never sees this file.
#
# The destination is copied into a private variable on purpose: a script
# under test that exports a different RA_COV_TRACE for its own children
# (coverage.sh does, when the suite tests coverage.sh itself) keeps writing
# its own lines to the trace it was started with.

if [[ -n "${RA_COV_TRACE:-}" ]]; then
  # Keep the user's own environment file in play, so a traced run sees the
  # same PATH and options as an untraced one. RA_COV_ORIG_ZDOTDIR is the
  # ZDOTDIR coverage.sh was started with; when that was unset, zsh would have
  # read $HOME/.zshenv, using whatever HOME the test passed.
  if [[ -r "${RA_COV_ORIG_ZDOTDIR:-$HOME}/.zshenv" ]]; then
    source "${RA_COV_ORIG_ZDOTDIR:-$HOME}/.zshenv"
  fi
  zmodload zsh/parameter
  typeset -g __ra_cov_out="$RA_COV_TRACE"
  TRAPDEBUG() {
    { print -r -- "${funcfiletrace[1]}" >> "$__ra_cov_out" } 2>/dev/null
  }
fi
