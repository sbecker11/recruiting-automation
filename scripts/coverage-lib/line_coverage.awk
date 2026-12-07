# Per-script line coverage for shell scripts, used by scripts/coverage.sh.
#
#   awk -f line_coverage.awk TRACE SCRIPT [SCRIPT ...]
#
# TRACE holds one "<script path>:<line number>" per command that ran, as
# written by trace.zsh / trace.bash, with paths spelled the same way as the
# SCRIPT arguments. Prints one tab-separated row per script:
#
#   <script> <lines run> <executable lines> <comma-separated lines not run>
#
# What counts as an executable line: a line that starts a command. Left out
# of the count are blank lines, comments, lines holding only a keyword or
# bracket (then, else, do, fi, done, esac, {, }, (, ), ;;), a bare
# `pattern)` of a case statement, and the `name() {` line of a function.
# A command that spans several lines — a backslash continuation, a quoted
# string with newlines in it, a here-document — counts once, on its first
# line, and is run if any of its lines was traced.
#
# Exits 3 if a script ends inside a quote or here-document, which means the
# reading of that script cannot be trusted.

function top() { return substr(st, length(st), 1) }
function push(c) { st = st c }
function pop() { st = substr(st, 1, length(st) - 1) }

# Walk one line, keeping the stack of open quotes and brackets in `st`:
#   S '...'   A $'...'   D "..."   C ( ... ) or $( ... )
function scan(line,    i, n, c, t, rest, tag) {
  n = length(line)
  cont = 0
  for (i = 1; i <= n; i++) {
    c = substr(line, i, 1)
    t = top()
    if (t == "S") { if (c == "'") pop(); continue }
    if (c == "\\") { if (i == n) cont = 1; i++; continue }
    if (t == "A") { if (c == "'") pop(); continue }
    if (t == "D") {
      if (c == "\"") pop()
      else if (c == "$" && substr(line, i + 1, 1) == "(") { push("C"); i++ }
      continue
    }
    if (c == "#" && (i == 1 || substr(line, i - 1, 1) ~ /[ \t;]/)) break
    if (c == "'") push("S")
    else if (c == "\"") push("D")
    else if (c == "$" && substr(line, i + 1, 1) == "'") { push("A"); i++ }
    else if (c == "(") push("C")
    else if (c == ")") { if (t == "C") pop() }
    else if (c == "<" && substr(line, i, 2) == "<<" && substr(line, i, 3) != "<<<" \
             && (i == 1 || substr(line, i - 1, 1) != "<")) {
      rest = substr(line, i + 2)
      if (match(rest, /^-?[ \t]*(\\?[A-Za-z_][A-Za-z0-9_]*|"[^"]+"|'[^']+')/)) {
        tag = substr(rest, 1, RLENGTH)
        hd_strip = (tag ~ /^-/)
        sub(/^-?[ \t]*/, "", tag)
        gsub(/["'\\]/, "", tag)
        hd_tag = tag
        i += 1 + RLENGTH
      }
    }
  }
}

function start_file() {
  st = ""; cont = 0; in_hd = 0; hd_tag = ""; unit = 0
  nfiles++
  files[nfiles] = FILENAME
}

function end_file(f) {
  if (st ~ /[SAD]/ || in_hd) {
    printf "line_coverage.awk: %s ends inside a quote or here-document\n", f > "/dev/stderr"
    bad = 1
  }
}

FILENAME == ARGV[1] {
  if (match($0, /:[0-9]+$/))
    hit[substr($0, 1, RSTART - 1), substr($0, RSTART + 1) + 0] = 1
  next
}

FNR == 1 {
  if (nfiles) end_file(files[nfiles])
  start_file()
}

{
  if (in_hd) {
    owner[FILENAME, FNR] = unit
    body = $0
    if (hd_strip) sub(/^\t+/, "", body)
    if (body == hd_tag) { in_hd = 0; hd_tag = "" }
    next
  }

  if (st ~ /[SAD]/ || cont) {
    owner[FILENAME, FNR] = unit
  } else {
    text = $0
    sub(/^[ \t]+/, "", text)
    if (text == "" || text ~ /^#/) {
      unit = 0
      next
    }
    if (text ~ /^(then|else|do|fi|done|esac|\{|\}|\(|\)|;;)[ \t]*(#.*)?$/ \
        || text ~ /^(\}|\)|done|fi|esac)([ \t]+[0-9]*(>&|>>?|<<<|<)[ \t]*[^ \t;|&]+)+[ \t]*(#.*)?$/ \
        || text ~ /^(function[ \t]+)?[A-Za-z_][A-Za-z0-9_:.-]*[ \t]*\(\)[ \t]*\{?[ \t]*(#.*)?$/ \
        || text ~ /^[^ \t()]+\)[ \t]*(#.*)?$/) {
      unit = 0
    } else {
      unit = FNR
      total[FILENAME]++
      units[FILENAME, total[FILENAME]] = FNR
    }
    owner[FILENAME, FNR] = unit
  }

  scan($0)
  if (hd_tag != "" && !cont && st !~ /[SAD]/) in_hd = 1
}

END {
  if (nfiles) end_file(files[nfiles])
  for (key in hit) {
    split(key, part, SUBSEP)
    if ((part[1], part[2]) in owner && owner[part[1], part[2]])
      ran[part[1], owner[part[1], part[2]]] = 1
  }
  for (f = 1; f <= nfiles; f++) {
    name = files[f]
    done = 0
    missing = ""
    for (u = 1; u <= total[name]; u++) {
      if ((name, units[name, u]) in ran) done++
      else missing = missing (missing == "" ? "" : ",") units[name, u]
    }
    printf "%s\t%d\t%d\t%s\n", name, done, total[name] + 0, missing
  }
  if (bad) exit 3
}
