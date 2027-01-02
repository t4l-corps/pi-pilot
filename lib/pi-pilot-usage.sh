# shellcheck shell=bash
# pi-pilot usage library: what the workers did and cost, and the budgets.
# Uses pi-pilot-common.sh; loads the models library when it needs it.
# Sourced by bin/pi-pilot. bash 3.2-compatible.

# ---------------------------------------------------------------- usage

cmd_usage() {
  local repo_filter="" since="" provider_filter="" sort=name json=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --repo) need_val "$@"; repo_filter="$2"; shift 2 ;;
      --since) need_val "$@"; since="$2"; shift 2 ;;
      --provider) need_val "$@"; provider_filter="$2"; shift 2 ;;
      --sort)
        need_val "$@"; sort="$2"; shift 2
        case "$sort" in runs|cost|name) ;; *) usage_die "--sort must be runs, cost or name" ;; esac ;;
      --json) json=1; shift ;;
      -h|--help) usage; exit 0 ;;
      *) usage_die "unknown argument: $1" ;;
    esac
  done
  if [ -n "$since" ]; then
    case "$since" in
      [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) ;;
      *) usage_die "--since must be YYYY-MM-DD" ;;
    esac
  fi

  if [ "$json" -eq 1 ]; then
    require_cmd jq
    { _usage_runs; _usage_budgets; } | jq -Rn --arg repo "$repo_filter" --arg since "$since" --arg provider "$provider_filter" '
      def known: if . == "" or . == "?" then null else . end;
      def num: if . == null or . == "" then null else tonumber end;
      def sums: {runs: (.[2] | num), input_tokens: (.[3] | num), output_tokens: (.[4] | num), cost_usd: (.[5] | num)};
      [inputs | split("\t")] as $rows
      | def group($kind): [$rows[] | select(.[0] == $kind) | {name: (.[1] | known)} + sums];
      {filters: {repo: ($repo | known), since: ($since | known), provider: ($provider | known)},
       total: ([$rows[] | select(.[0] == "total") | sums][0] // {runs: 0, input_tokens: 0, output_tokens: 0, cost_usd: 0}),
       repos: group("repo"), models: group("model"), months: group("month"),
       failures: [$rows[] | select(.[0] == "failure") | {exit_code: (.[1] | num), runs: (.[2] | num)}],
       budgets: [$rows[] | select(.[0] == "budget")
         | {provider: .[1], kind: .[2], percent: (.[3] | num), resets: (.[4] | known), window: (.[5] | known),
            spent_usd: (.[6] | num), amount_usd: (.[7] | num), period_start: (.[8] | known), estimated_runs: (.[9] | num)}]}'
  else
    _usage_runs
    [ ! -d "$PI_PILOT_HOME/logs" ] || _usage_budgets
  fi
}

_usage_runs() { # reads the options of cmd_usage; with json=1 it prints tab-separated rows
  local root="$PI_PILOT_HOME/logs"
  if [ ! -d "$root" ]; then
    [ "$json" -eq 1 ] || echo "no runs"
    return 0
  fi

  local repo_dir repo sum
  {
    for repo_dir in "$root"/*; do
      [ -d "$repo_dir" ] || continue
      repo=$(basename "$repo_dir")
      [ -n "$repo_filter" ] && [ "$repo" != "$repo_filter" ] && continue
      for sum in "$repo_dir"/*.summary.md; do
        [ -f "$sum" ] || continue
        printf '%s\t%s\n' "$repo" "$sum"
      done
    done
  } | awk -F'\t' -v since="$since" -v provider="$provider_filter" -v by="$sort" -v json="$json" '
    function parse_date(ts) {
      return substr(ts, 1, 4) "-" substr(ts, 5, 2) "-" substr(ts, 7, 2)
    }
    function parse_month(ts) {
      return substr(ts, 1, 4) "-" substr(ts, 5, 2)
    }
    function trim(s) {
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", s)
      return s
    }
    function parse_model(line) {
      sub(/^- Model: /, "", line)
      sub(/[[:space:]]+\(thinking[^)]*\)/, "", line)
      return trim(line)
    }
    function parse_exit(line) {
      sub(/^- Exit code: /, "", line)
      return line + 0
    }
    function parse_tokens(line, arr) {
      sub(/^- Tokens: in /, "", line)
      split(line, arr, ", out ")
      return 0
    }
    function parse_cost(line) {
      sub(/^- Cost \(USD\): /, "", line)
      return line + 0
    }
    function sort_keys(src, dst,    n, i, j, key) {
      n = 0
      for (key in src) dst[++n] = key
      for (i = 2; i <= n; i++) {
        key = dst[i]
        j = i - 1
        while (j > 0 && dst[j] > key) {
          dst[j + 1] = dst[j]
          j--
        }
        dst[j + 1] = key
      }
      return n
    }
    function sort_numeric(src, dst,    n, i, j, key) {
      n = 0
      for (key in src) dst[++n] = key + 0
      for (i = 2; i <= n; i++) {
        key = dst[i]
        j = i - 1
        while (j > 0 && dst[j] > key) {
          dst[j + 1] = dst[j]
          j--
        }
        dst[j + 1] = key
      }
      return n
    }
    # Names in order, or the highest runs or cost first and then by name.
    function sort_by(names, runs, cost, dst,    n, i, j, key) {
      n = sort_keys(names, dst)
      if (by == "name") return n
      for (i = 2; i <= n; i++) {
        key = dst[i]
        j = i - 1
        while (j > 0 && (by == "runs" ? runs[dst[j]] < runs[key] : cost[dst[j]] < cost[key])) {
          dst[j + 1] = dst[j]
          j--
        }
        dst[j + 1] = key
      }
      return n
    }
    function row(kind, key, runs, tin, tout, cost) {
      if (json) printf "%s\t%s\t%d\t%d\t%d\t%.6f\n", kind, key, runs, tin, tout, cost
      else printf fmt_row, key, runs, tin, tout, cost
    }
    function header(kind) { if (!json) printf fmt_hdr, kind, "runs", "in", "out", "cost" }
    function gap() { if (!json) print "" }
    BEGIN { n = 0 }
    {
      repo = $1
      path = $2
      fn = path
      sub(".*/", "", fn)
      if (fn !~ /-[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9]\.summary\.md$/) next
      if (match(fn, /[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9]\.summary\.md$/)) {
        ts = substr(fn, RSTART, 15)
      } else next
      run_date = parse_date(ts)
      if (since != "" && run_date < since) next
      month = parse_month(ts)
      model = "?"
      code = 0
      in_tok = 0
      out_tok = 0
      cost = 0
      while ((getline line < path) > 0) {
        if (line ~ /^- Model: /) model = parse_model(line)
        else if (line ~ /^- Exit code: /) code = parse_exit(line)
        else if (line ~ /^- Tokens: in /) {
          parse_tokens(line, toks)
          in_tok = toks[1] + 0
          out_tok = toks[2] + 0
        }
        else if (line ~ /^- Cost \(USD\): /) cost = parse_cost(line)
      }
      close(path)
      if (provider != "" && substr(model, 1, length(provider)+1) != provider "/") next
      n++
      r_runs[repo]++; r_in[repo] += in_tok; r_out[repo] += out_tok; r_cost[repo] += cost
      m_runs[model]++; m_in[model] += in_tok; m_out[model] += out_tok; m_cost[model] += cost
      mo_runs[month]++; mo_in[month] += in_tok; mo_out[month] += out_tok; mo_cost[month] += cost
      t_runs++; t_in += in_tok; t_out += out_tok; t_cost += cost
      if (code != 0) f_code[code]++
    }
    END {
      if (n == 0) { if (!json) print "no runs"; exit 0 }
      width = 5
      for (k in r_runs) if (length(k) > width) width = length(k)
      for (k in m_runs) if (length(k) > width) width = length(k)
      for (k in mo_runs) if (length(k) > width) width = length(k)
      if (width < 20) width = 20
      fmt_hdr = "%-" width "s %6s %10s %10s %12s\n"
      fmt_row = "%-" width "s %6d %10d %10d %12.4f\n"

      header("repo")
      nr = sort_by(r_runs, r_runs, r_cost, keys)
      for (i = 1; i <= nr; i++) { k = keys[i]; row("repo", k, r_runs[k], r_in[k], r_out[k], r_cost[k]) }
      row("total", "total", t_runs, t_in, t_out, t_cost)

      gap()
      header("model")
      nr = sort_by(m_runs, m_runs, m_cost, keys)
      for (i = 1; i <= nr; i++) { k = keys[i]; row("model", k, m_runs[k], m_in[k], m_out[k], m_cost[k]) }

      gap()
      header("month")
      nr = sort_keys(mo_runs, keys)
      for (i = 1; i <= nr; i++) { k = keys[i]; row("month", k, mo_runs[k], mo_in[k], mo_out[k], mo_cost[k]) }

      gap()
      if (!json) print "failures:"
      nr = sort_numeric(f_code, keys)
      for (i = 1; i <= nr; i++) {
        k = keys[i]
        printf (json ? "failure\t%d\t%d\n" : "exit %d: %d\n"), k, f_code[k]
      }
    }
  '
}

_usage_budgets() { # reads the options of cmd_usage; with json=1 it prints tab-separated rows
  if load_models_lib 2>/dev/null; then
    local rule prov spec bs spent amount pct reset start est any=0
    while read -r rule prov spec; do
      [ "$rule" = budget ] || continue
      [ "$spec" = none ] && continue
      [ -n "$provider_filter" ] && [ "$prov" != "$provider_filter" ] && continue
      bs=$(budget_status "$prov" 2>/dev/null)
      [ "$bs" = none ] && [ "$spec" != go-usage ] && continue
      if [ "$json" -eq 1 ]; then
        if [ "$bs" = none ]; then printf 'budget\t%s\tgo-usage\n' "$prov"; continue; fi
        read -r spent amount pct reset start < <(echo "$bs")
        if [ "$amount" = go ]; then
          printf 'budget\t%s\tgo-usage\t%s\t%s\t%s\n' "$prov" "$pct" "$reset" "$start"
        else
          read -r _ est < <(provider_spend "$prov" "$start")
          printf 'budget\t%s\tusd\t%s\t%s\t\t%s\t%s\t%s\t%s\n' "$prov" "$pct" "$reset" "$spent" "${amount%%/*}" "$start" "$est"
        fi
        continue
      fi
      if [ "$any" -eq 0 ]; then echo; echo "budget:"; any=1; fi
      if [ "$bs" = none ]; then printf '%s  go-usage  %s\n' "$prov" "$(go_usage_missing)"; continue; fi
      read -r spent amount pct reset start < <(echo "$bs")
      if [ "$amount" = go ]; then
        printf '%s  go-usage  %s  (binding: %s %s%%, resets %s)\n' "$prov" "$(go_usage_line)" "$start" "$pct" "$reset"
        continue
      fi
      read -r _ est < <(provider_spend "$prov" "$start")
      printf '%s  %s/%s USD  %s%%  period %s..%s  (%s estimated)\n' "$prov" "$spent" "$amount" "$pct" "$start" "$reset" "$est"
    done < <(_policy_rules 2>/dev/null)
  fi
}
