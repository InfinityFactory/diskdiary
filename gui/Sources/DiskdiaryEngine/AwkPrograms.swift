// The awk programs of `changes` and `diff`, as the zsh script ran them.
// Kept as programs for awk, so their output (number formats, the order of
// equal sizes) stays exactly the same.

let AWK_CHANGES = #"""
    function parent(p,  i) { i = match(p, /\/[^\/]*$/); return i > 1 ? substr(p, 1, i - 1) : "" }
    function esc(t) { gsub(/\\/, "\\\\", t); gsub(/"/, "\\\"", t); gsub(/\t/, "\\t", t); gsub(/\r/, "\\r", t); gsub(/[\001-\037\177]/, "", t); return t }
    function human(k) { return k >= 1048576 ? sprintf("%.1f GB", k / 1048576) : k >= 1024 ? sprintf("%.0f MB", k / 1024) : sprintf("%d KB", k) }
    {
      kb = $1; p = $0; sub(/^[0-9]+\t/, "", p)
      p = substr(p, length(dest) + 1); snap = p; sub(/\/.*/, "", snap)
      if (snap == first) next
      rel = substr(p, length(snap) + 1)
      size[rel] += kb
    }
    END {
      total = size[""]; min = total / 50; if (min < 1024) min = 1024
      for (d in size) if (size[d] >= min) cand[d] = 1
      for (d in cand) own[d] = size[d]
      for (d in cand) if (d != "") own[parent(d)] -= size[d]
      m = 0
      for (d in cand) if (own[d] >= min) { m++; key[m] = d }
      for (i = 2; i <= m; i++) { v = key[i]; for (j = i - 1; j >= 1 && own[key[j]] < own[v]; j--) key[j + 1] = key[j]; key[j + 1] = v }
      if (m > 15) m = 15
      if (json) {
        printf "{\"job\":\"%s\",\"backups\":%d,\"total_kb\":%d,\"items\":[", esc(job), n, total
        for (i = 1; i <= m; i++) printf "%s{\"path\":\"%s\",\"kb\":%d}", (i > 1 ? "," : ""), esc(key[i] == "" ? "/" : key[i]), own[key[i]]
        print "]}"
      } else {
        printf "%s: %s of new data in the last %d backup(s), about %s each\n", job, human(total), n, human(total / n)
        for (i = 1; i <= m; i++) printf "  %9s  %s\n", human(own[key[i]]), (key[i] == "" ? "(files at the top)" : key[i])
        if (m) print "Exclude a folder you do not need with: exclude = /PATH/"
      }
    }
"""#

let AWK_DIFF_LIST = #"""
      $1 ~ /^\*deleting/ { print "deleted\t\t" substr($0, length($1 $2) + 3); next }
      $1 ~ /^\.d/ { next }
      {
        p = substr($0, length($1 $2) + 3); sz = ($1 ~ /^.f/) ? $2 : ""
        print (($1 ~ /\+\+\+\+\+\+\+\+\+$/) ? "added" : "changed") "\t" sz "\t" p
      }
"""#

let AWK_DIFF_REPORT = #"""
      function esc(t) { gsub(/\\/, "\\\\", t); gsub(/"/, "\\\"", t); gsub(/\t/, "\\t", t); gsub(/\r/, "\\r", t); gsub(/[\001-\037\177]/, "", t); return t }
      function human(b) { return b >= 1e9 ? sprintf("%.1f GB", b / 1e9) : b >= 1e6 ? sprintf("%.1f MB", b / 1e6) : b >= 1e3 ? sprintf("%.0f KB", b / 1e3) : sprintf("%d B", b) }
      { n[$1]++; bytes += $2; k[NR] = $1; s[NR] = $2; p[NR] = $3 }
      END {
        if (json) {
          printf "{\"job\":\"%s\",\"from\":\"%s\",\"to\":\"%s\",\"added\":%d,\"changed\":%d,\"deleted\":%d,\"bytes\":%.0f,\"items\":[", esc(job), old, new, n["added"], n["changed"], n["deleted"], bytes
          for (i = 1; i <= NR; i++) printf "%s{\"change\":\"%s\",\"path\":\"%s\",\"size\":%s}", (i > 1 ? "," : ""), k[i], esc(p[i]), (s[i] == "" ? "null" : s[i])
          print "]}"
        } else {
          printf "%s: %s -> %s: %d added, %d changed, %d deleted (%s of new data)\n", job, old, new, n["added"], n["changed"], n["deleted"], human(bytes)
          for (i = 1; i <= NR; i++) printf "%s %s\n", (k[i] == "added" ? "+" : k[i] == "changed" ? "~" : "-"), p[i]
        }
      }
"""#

