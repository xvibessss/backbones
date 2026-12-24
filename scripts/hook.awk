# hook.awk — reads the JSON a Claude Code PreToolUse hook gets on stdin and prints,
# one per line (tab-separated), what guard.sh needs. POSIX awk, run with LC_ALL=C.
#
#   MODE <permission_mode>
#   CWD  <cwd>
#   CMD  <words of one simple command, joined by \037>     (repeated, in order)
#   WRAP <text>     a push or deploy hidden in a wrapper (bash -c, eval, "$(…)", …)
#
# It splits a command line on ; & | ( ) and newlines, honours quotes, backslashes
# and comments, and skips heredoc bodies: a commit message that talks about
# `git push` is not a push. It is not a shell parser; what it can't read is WRAP.

function unjson(s,   out, i, c, n) {
  out = ""; n = length(s)
  for (i = 1; i <= n; i++) {
    c = substr(s, i, 1)
    if (c != "\\") { out = out c; continue }
    i++; c = substr(s, i, 1)
    if (c == "n") out = out "\n"
    else if (c == "t") out = out "\t"
    else if (c == "r") out = out "\n"
    else if (c == "b" || c == "f") out = out " "
    else if (c == "u") { out = out hexchar(substr(s, i + 1, 4)); i += 4 }
    else out = out c
  }
  return out
}
function hexchar(h,   i, v) {
  h = tolower(h); v = 0
  for (i = 1; i <= 4; i++) v = v * 16 + index("0123456789abcdef", substr(h, i, 1)) - 1
  return (v > 0 && v < 128) ? sprintf("%c", v) : "?"
}
function flat(s) { gsub(/[\t\n\037]/, " ", s); return s }
function risky(s) {
  return s ~ /git(\.exe)?[^a-zA-Z0-9].*push/ || s ~ /gh(\.exe)?[ \t].*merge/ || \
         s ~ /(vercel|netlify).*(-prod|promote)/ || s ~ /(npm|yarn|pnpm|bun)[ \t].*publish/ || \
         s ~ /b(ack)?bones(\.sh)?["']?[ \t].*(approve|kill|guard|reset)/
}

# Remove heredoc bodies; keep them in `bodies` in case a shell reads one.
function strip_heredocs(s,   n, lines, i, out, word, t, l) {
  n = split(s, lines, "\n"); out = ""; word = ""; bodies = ""
  for (i = 1; i <= n; i++) {
    l = lines[i]
    if (word != "") {
      t = l; gsub(/^[ \t]+|[ \t]+$/, "", t)
      if (t == word) word = ""; else bodies = bodies l "\n"
      continue
    }
    out = out l "\n"
    t = l; gsub(/<<</, "", t)
    if (match(t, /<<-?[ \t]*["'\\]?[A-Za-z_][A-Za-z0-9_]*/)) {
      word = substr(t, RSTART, RLENGTH); sub(/^<<-?[ \t]*["'\\]?/, "", word)
    }
  }
  return out
}

function end_word() { if (inword) { words[++nw] = w; w = ""; inword = 0 } }
function end_cmd(   i, line, first) {
  end_word()
  if (nw > 0) {
    line = flat(words[1])
    for (i = 2; i <= nw; i++) line = line "\037" flat(words[i])
    print "CMD\t" line
  }
  nw = 0
}
function split_cmd(s,   i, n, c, nx, q, prev) {
  n = length(s); q = ""; w = ""; inword = 0; nw = 0; prev = ""
  for (i = 1; i <= n; i++) {
    c = substr(s, i, 1); nx = substr(s, i + 1, 1)
    if (q == "'") { if (c == "'") q = ""; else w = w c }
    else if (q == "\"") {
      if (c == "\"") q = ""
      else if (c == "\\" && (nx == "\"" || nx == "\\" || nx == "$" || nx == "`")) { w = w nx; i++ }
      else {
        # "$(…)" and "`…`" run commands from inside the quotes: collect their text
        if (depth > 0 || tick) subs = subs c
        if (c == "`") tick = !tick
        else if (c == "$" && nx == "(" && depth == 0) { depth = 1; subs = subs " "; w = w c nx; i++; continue }
        else if (depth > 0 && c == "(") depth++
        else if (depth > 0 && c == ")") depth--
        w = w c
      }
    }
    else if (c == "'" || c == "\"") { q = c; inword = 1 }
    else if (c == "\\") {
      if (nx == "\n") i++                       # line continuation
      # a Windows path (C:\tools\git.exe) or a PowerShell one: keep the separator
      else if (w ~ /^[A-Za-z]:/ && nx ~ /[A-Za-z0-9_.]/) w = w "/"
      else { w = w nx; inword = 1; i++ }
    }
    else if (c == "#" && !inword) { while (i < n && substr(s, i + 1, 1) != "\n") i++ }
    else if (c == " " || c == "\t") end_word()
    else if (c == ">" || c == "<") {            # `push>/dev/null` is two words, `2>&1` one
      if (w !~ /^[0-9&<>]*$/) end_word()
      w = w c; inword = 1
    }
    else if (c == "&" && (prev == ">" || nx == ">")) w = w c
    else if (index(";&|()\n`", c)) end_cmd()
    else { w = w c; inword = 1 }
    prev = c
  }
  end_cmd()
  return q == ""
}

{ input = input $0 "\n" }

END {
  s = input
  while (match(s, /"([^"\\]|\\.)*"/)) {
    tok = substr(s, RSTART + 1, RLENGTH - 2); s = substr(s, RSTART + RLENGTH)
    if (s !~ /^[ \t\r\n]*:/) continue
    sub(/^[ \t\r\n]*:[ \t\r\n]*/, "", s)
    if (substr(s, 1, 1) != "\"" || !match(s, /"([^"\\]|\\.)*"/)) continue
    val = substr(s, RSTART + 1, RLENGTH - 2); s = substr(s, RSTART + RLENGTH)
    if (!(tok in seen)) { seen[tok] = 1; v[tok] = val }
  }
  print "MODE\t" flat(unjson(v["permission_mode"]))
  print "CWD\t" flat(unjson(v["cwd"]))
  if (!("command" in seen)) { print "WRAP\t(unreadable hook input)"; exit }
  raw = unjson(v["command"]); clean = strip_heredocs(raw)
  closed = split_cmd(clean)
  if (risky(subs) || (!closed && risky(clean))) print "WRAP\t" substr(flat(clean), 1, 200)
  else if (risky(bodies) && clean ~ /(^|[^A-Za-z0-9_])(ba|z|da|k)?sh([ \t]|\n)/) print "WRAP\t" substr(flat(bodies), 1, 200)
}
