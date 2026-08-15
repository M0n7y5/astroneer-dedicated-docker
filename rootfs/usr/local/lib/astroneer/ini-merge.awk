# Merge a patch into a UE4 .ini file in place-preserving fashion.
#
#   awk -f ini-merge.awk patch.tsv target.ini
#
# patch.tsv lines are "section<TAB>key<TAB>value". Everything the patch does not
# mention (comments, ordering, unknown keys, repeated struct keys such as
# PlayerProperties) is emitted unchanged. A key named by the patch is rewritten
# at its first occurrence inside its section; later duplicates of that same key
# are dropped so scalar settings cannot end up ambiguous. Missing keys are
# appended to the end of their section, missing sections to the end of the file.

BEGIN {
  FS = "\t"
  section_count = 0
}

# ---- pass 1: the patch ----
NR == FNR {
  if ($0 ~ /^[[:space:]]*$/) next
  sec = $1
  key = $2
  val = $3
  if (!((sec) in seen_section)) {
    seen_section[sec] = 1
    sections[++section_count] = sec
    key_count[sec] = 0
  }
  if (!((sec SUBSEP key) in want)) {
    keys[sec, ++key_count[sec]] = key
  }
  want[sec, key] = val
  next
}

# ---- pass 2: the target file ----
{
  sub(/\r$/, "")
}

/^[[:space:]]*\[/ {
  flush_section(cur)
  cur = $0
  sub(/^[[:space:]]*\[/, "", cur)
  sub(/\][[:space:]]*$/, "", cur)
  present[cur] = 1
  print
  next
}

{
  line = $0
  probe = line
  sub(/^[[:space:]]+/, "", probe)
  idx = index(probe, "=")
  if (idx > 0 && probe !~ /^[;#]/) {
    k = substr(probe, 1, idx - 1)
    gsub(/[[:space:]]+$/, "", k)
    if ((cur SUBSEP k) in want) {
      if ((cur SUBSEP k) in written) next # collapse duplicates
      written[cur, k] = 1
      print k "=" want[cur, k]
      next
    }
  }
  print
}

END {
  flush_section(cur)
  for (i = 1; i <= section_count; i++) {
    sec = sections[i]
    if (sec in present) continue
    print ""
    print "[" sec "]"
    for (j = 1; j <= key_count[sec]; j++) {
      k = keys[sec, j]
      if ((sec SUBSEP k) in written) continue
      written[sec, k] = 1
      print k "=" want[sec, k]
    }
  }
}

# Append the keys of `sec` that the file did not already contain, just before we
# move on to the next section (or end of file).
function flush_section(sec,    j, k) {
  if (sec == "" || !(sec in seen_section)) return
  for (j = 1; j <= key_count[sec]; j++) {
    k = keys[sec, j]
    if ((sec SUBSEP k) in written) continue
    written[sec, k] = 1
    print k "=" want[sec, k]
  }
}
