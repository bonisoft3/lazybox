#!/usr/bin/env nu

# Generate cross-platform mise lockfiles using mise lock
# Can be used standalone or imported by other tools

# Run mise operations in a directory with environment setup
def run_mise_in_directory [dir: string, token: string, operations: closure] {
    let original_dir = (pwd)
    cd $dir

    with-env {GITHUB_TOKEN: $token} {
        try {
            do $operations
        } catch {|e|
            cd $original_dir
            error make {msg: $e.msg}
        }
    }

    cd $original_dir
}

# Get GitHub token with fallback
def get_github_token [] {
    try {
        (^gh auth token | str trim)
    } catch {
        ""
    }
}

# Verify GitHub auth and show warnings
def verify_github_auth [token: string] {
    if ($token | is-empty) {
        print "⚠️  Warning: No GitHub authentication found. May hit API rate limits."
        return false
    }

    try {
        ^gh auth status
        return true
    } catch {
        print "⚠️  Warning: No GitHub authentication. May hit API rate limits."
        return false
    }
}

# Mise maps `.mise.toml` to `mise.lock` (never `.mise.lock`).
export def resolve_lockfile_path [mise_toml: string] {
    let raw_dir = ($mise_toml | path dirname)
    let dir = if ($raw_dir | is-empty) { "." } else { $raw_dir }
    let stem = ($mise_toml | path parse | get stem | str trim --left --char '.')
    let lock_stem = if ($stem | is-empty) { "mise" } else { $stem }
    $dir | path join $"($lock_stem).lock"
}

def normalize_path [p: string] {
    let raw_parent = ($p | path dirname)
    let parent = if ($raw_parent | is-empty) { "." } else { $raw_parent }
    let exp_parent = if ($parent | path exists) { $parent | path expand } else { $parent | path expand -n }
    $exp_parent | path join ($p | path basename)
}

def ceiling_env [dir_abs: string] {
    let parent = ($dir_abs | path dirname)
    if ($parent | is-empty) or ($parent == $dir_abs) { {} } else { {MISE_CEILING_PATHS: $parent} }
}

def lex_type [p: string]: nothing -> string {
    let t: any = ($p | path expand --no-symlink | path type)
    $t | default ""
}

export def current_pid_namespace [] {
    if $nu.os-info.name == "windows" {
        let comp = (($env.COMPUTERNAME? | default "") | str trim | str lowercase)
        if ($comp | is-empty) {
            {known: false, id: $"unknown:(random uuid)"}
        } else {
            {known: true, id: $"win:($comp)"}
        }
    } else {
        let hr = (try { (do { ^hostname } | complete) } catch { {exit_code: 127, stdout: "", stderr: ""} })
        let cmd_host = if $hr.exit_code == 0 { $hr.stdout | str trim } else { "" }
        let host = if (not ($cmd_host | is-empty)) {
            $cmd_host
        } else if ($nu.os-info.name == "linux") and ((lex_type "/proc/sys/kernel/hostname") == "file") {
            try { open --raw "/proc/sys/kernel/hostname" | str trim } catch { "" }
        } else {
            ""
        }
        if ($host | is-empty) {
            return {known: false, id: $"unknown:(random uuid)"}
        }
        if $nu.os-info.name == "linux" {
            if (lex_type "/proc/self/ns/pid") == "" {
                return {known: false, id: $"unknown:(random uuid)"}
            }
            let ns_r = (try { (do { ^readlink /proc/self/ns/pid } | complete) } catch { {exit_code: 127, stdout: "", stderr: ""} })
            let pid_ns = if $ns_r.exit_code == 0 { $ns_r.stdout | str trim } else { "" }
            if ($pid_ns | is-empty) {
                return {known: false, id: $"unknown:(random uuid)"}
            }
            {known: true, id: $"unix:($host):($pid_ns)"}
        } else {
            {known: true, id: $"unix:($host):"}
        }
    }
}

def try_acquire_lock_token [lock_path: string, token_json: string] {
    let existing = (lex_type $lock_path)
    if ($existing != "") and ($existing != "file") {
        error make {msg: $"Lockfile mutex path ($lock_path) has unexpected type ($existing)"}
    }
    let claim = $"($lock_path).claim-($nu.pid)-(random uuid)"
    $token_json | save --raw -f $claim
    let r = if $nu.os-info.name == "windows" {
        (do {
            with-env {LAZYBOX_DST: $lock_path, LAZYBOX_SRC: $claim} {
                ^cmd /d /c 'mklink /H "%LAZYBOX_DST%" "%LAZYBOX_SRC%"'
            }
        } | complete)
    } else {
        (do { ^ln $claim $lock_path } | complete)
    }
    rm -f $claim
    if $r.exit_code == 0 {
        let after_type = (lex_type $lock_path)
        if $after_type != "file" {
            let stray = ($lock_path | path join ($claim | path basename))
            if (lex_type $stray) == "file" {
                rm -f $stray
            }
            error make {msg: $"Lockfile mutex path ($lock_path) resolved to unexpected type ($after_type)"}
        }
    }
    $r
}

def pid_start_identity [pid: int]: nothing -> string {
    if $nu.os-info.name == "linux" {
        let stat_p = $"/proc/($pid)/stat"
        if (lex_type $stat_p) == "file" {
            let raw = (try { open --raw $stat_p } catch { "" })
            if (($raw | describe) == "string") and (not ($raw | is-empty)) {
                let fields = ($raw | str replace -r '^.*\)\s*' '' | split row ' ')
                if ($fields | length) > 19 {
                    let st = (($fields | get 19) | str trim)
                    if not ($st | is-empty) {
                        return $"stat:($st)"
                    }
                }
            }
        }
    }
    let matched = (try { ps -l | where pid == $pid } catch { [] })
    if ($matched | is-empty) {
        ""
    } else {
        $"ts:(($matched | get 0.start_time | into int))"
    }
}

def confirm_owner_dead [lock_path: string, my_ns: record] {
    let ltype = (lex_type $lock_path)
    if $ltype == "" {
        return {vanished: true, dead: false, pid: 0, token: ""}
    }
    if $ltype != "file" {
        error make {msg: $"Lockfile mutex ($lock_path) has unexpected type ($ltype)"}
    }
    let rr = (try { {ok: true, val: (open --raw $lock_path | str trim), err: ""} } catch {|e| {ok: false, val: "", err: $e.msg} })
    if not $rr.ok {
        if (lex_type $lock_path) == "" {
            return {vanished: true, dead: false, pid: 0, token: ""}
        }
        error make {msg: $"Failed to read lockfile mutex ($lock_path): ($rr.err)"}
    }
    let raw_token = $rr.val
    let parsed = (try { $raw_token | from json } catch { null })
    if ($parsed == null) or (($parsed | describe -d).type != "record") {
        error make {msg: $"Malformed lockfile mutex token '($raw_token)' at ($lock_path)"}
    }
    let owner_ns = ($parsed | get -o ns)
    let owner_ns_known = ($parsed | get -o ns_known | default true)
    let owner_pid = ($parsed | get -o pid)
    let owner_start = ($parsed | get -o start_id | default "")
    if (($owner_ns | describe) != "string") or (($owner_ns_known | describe) != "bool") or (($owner_pid | describe) != "int") or ($owner_pid <= 0) or (($owner_start | describe) != "string") {
        error make {msg: $"Invalid lockfile mutex owner metadata '($raw_token)' at ($lock_path)"}
    }
    if (not $my_ns.known) or (not $owner_ns_known) or ($owner_ns != $my_ns.id) {
        return {vanished: false, dead: false, pid: $owner_pid, token: $raw_token}
    }
    if $nu.os-info.name == "windows" {
        let tl = (do { ^tasklist /FI $"PID eq ($owner_pid)" /NH /FO CSV } | complete)
        if $tl.exit_code != 0 {
            error make {msg: $"tasklist failed checking PID ($owner_pid) for ($lock_path): ($tl.stderr | str trim)"}
        }
        let alive = ($tl.stdout | lines | any {|l| $l =~ $"\"($owner_pid)\"" })
        if not $alive {
            return {vanished: false, dead: true, pid: $owner_pid, token: $raw_token}
        }
        if not ($owner_start | is-empty) {
            let live_start = (pid_start_identity $owner_pid)
            if (not ($live_start | is-empty)) and ($live_start != $owner_start) {
                return {vanished: false, dead: true, pid: $owner_pid, token: $raw_token}
            }
        }
        {vanished: false, dead: false, pid: $owner_pid, token: $raw_token}
    } else {
        let k = (do { ^kill -0 $"($owner_pid)" } | complete)
        if $k.exit_code == 0 {
            if not ($owner_start | is-empty) {
                let live_start = (pid_start_identity $owner_pid)
                if (not ($live_start | is-empty)) and ($live_start != $owner_start) {
                    return {vanished: false, dead: true, pid: $owner_pid, token: $raw_token}
                }
            }
            {vanished: false, dead: false, pid: $owner_pid, token: $raw_token}
        } else if ($k.stderr =~ '(?i)not permitted|eperm') {
            {vanished: false, dead: false, pid: $owner_pid, token: $raw_token}
        } else if ($k.stderr =~ '(?i)no such process|esrch') {
            {vanished: false, dead: true, pid: $owner_pid, token: $raw_token}
        } else {
            error make {msg: $"kill -0 ($owner_pid) failed for ($lock_path): ($k.stderr | str trim)"}
        }
    }
}

def reclaim_dead_token [target_lock: string, expected_pid: int, expected_token: string, my_ns: record, my_token: string, guard_suffix: string] {
    let guard_path = $"($target_lock).reclaim-($expected_pid)($guard_suffix)"
    let gr = (try_acquire_lock_token $guard_path $my_token)
    if $gr.exit_code != 0 {
        let gp = (confirm_owner_dead $guard_path $my_ns)
        if $gp.vanished and (not ($gr.stderr =~ '(?i)exists')) {
            error make {msg: $"Failed to acquire reclaim guard ($guard_path): ($gr.stderr | str trim)"}
        }
        if $gp.dead and ($guard_suffix | is-empty) {
            let _ = (reclaim_dead_token $guard_path $gp.pid $gp.token $my_ns $my_token $"-($gp.pid)")
        }
        return false
    }
    mut removed = false
    try {
        let again = (confirm_owner_dead $target_lock $my_ns)
        if $again.dead and ($again.token == $expected_token) {
            rm -f $target_lock
            $removed = true
        }
    } catch {|e|
        rm -f $guard_path
        error make {msg: $e.msg}
    }
    rm -f $guard_path
    $removed
}

export def with_lockfile_mutex [target_abs: string, body: closure, --max-attempts: int = 600] {
    mkdir ($target_abs | path dirname)
    let lock_path = $"($target_abs).lazybox-lock"
    let my_ns = (current_pid_namespace)
    let my_start = (pid_start_identity $nu.pid)
    let my_token = ({ns: $my_ns.id, ns_known: $my_ns.known, pid: $nu.pid, start_id: $my_start} | to json -r)
    mut acquired = false
    mut attempts = 0
    while not $acquired {
        let r = (try_acquire_lock_token $lock_path $my_token)
        if $r.exit_code == 0 {
            $acquired = true
        } else if ($r.stderr =~ '(?i)exists') or ((lex_type $lock_path) != "") {
            let probe = (confirm_owner_dead $lock_path $my_ns)
            let reclaimed_now = if $probe.dead {
                reclaim_dead_token $lock_path $probe.pid $probe.token $my_ns $my_token ""
            } else {
                false
            }
            $attempts = $attempts + 1
            if $attempts >= $max_attempts {
                error make {msg: $"Timed out waiting for lockfile mutex ($lock_path) for ($target_abs)"}
            }
            if (not $reclaimed_now) and (not $probe.vanished) {
                sleep 100ms
            }
        } else {
            error make {msg: $"Failed to acquire lockfile mutex ($lock_path): ($r.stderr | str trim)"}
        }
    }
    let res = (try {
        {val: (do $body)}
    } catch {|e|
        rm -f $lock_path
        error make {msg: $e.msg}
    })
    rm -f $lock_path
    $res.val
}

def link_stage_entry [src: string, dst: string] {
    if $nu.os-info.name == "windows" {
        let st = (try { $src | path type } catch { "" })
        if $st == "dir" {
            let j = (do {
                with-env {LAZYBOX_DST: $dst, LAZYBOX_SRC: $src} {
                    ^cmd /d /c 'mklink /J "%LAZYBOX_DST%" "%LAZYBOX_SRC%"'
                }
            } | complete)
            if $j.exit_code != 0 {
                error make {msg: $"mklink /J failed for ($src): ($j.stderr | str trim)"}
            }
        } else {
            let h = (do {
                with-env {LAZYBOX_DST: $dst, LAZYBOX_SRC: $src} {
                    ^cmd /d /c 'mklink /H "%LAZYBOX_DST%" "%LAZYBOX_SRC%"'
                }
            } | complete)
            if $h.exit_code != 0 {
                cp -f $src $dst
            }
        }
    } else {
        ^ln -s $src $dst
    }
}

def detect_workspace_root [dir_abs: string] {
    mut probe = $dir_abs
    while true {
        if (($probe | path join ".git") | path exists) or (($probe | path join "cue.mod") | path exists) {
            return $probe
        }
        let p = ($probe | path dirname)
        if ($p | is-empty) or ($p == $probe) {
            return ""
        }
        $probe = $p
    }
    ""
}

def extract_parent_refs_from_text [raw: string] {
    let unescaped = ($raw | str replace -a '\"' '"' | str replace -a "\\'" "'")
    let dq_matches = ($unescaped | parse --regex '"(?<rel>(?:\.\.[\\/])+[^"\r\n]+)"' | get rel)
    let sq_matches = ($unescaped | parse --regex r#'(?<rel>(?:\.\.[\\/])+[^'\r\n]+)'# | get rel)
    let bare_matches = ($unescaped | parse --regex '(?:^|[^.\w"''])(?<rel>(?:\.\.[\\/])+[^\s"''`|&;)}]+)' | get rel)
    [...$dq_matches ...$sq_matches ...$bare_matches] | uniq
}

def scan_parent_refs [dir_abs: string, toml_abs: string, default_up: int] {
    let task_dir = ($dir_abs | path join ".mise" "tasks")
    let task_files = if (lex_type $task_dir) == "dir" {
        ls -a $task_dir
        | where {|x| (($x.name | path basename) not-in ["." ".."]) and (($x.name | path type) == "file") }
        | get name
    } else {
        []
    }
    let local_candidates = (
        ls -a $dir_abs
        | where {|x| (($x.name | path basename) not-in ["." ".."]) and ($x.name != $toml_abs) and (($x.name | path type) == "file") }
        | each {|x| {path: $x.name, bname: ($x.name | path basename)} }
    )
    mut pending_paths = [$toml_abs ...$task_files]
    mut visited = {}
    mut all_rels = []
    while not ($pending_paths | is-empty) {
        let cur_path = ($pending_paths | first)
        $pending_paths = ($pending_paths | skip 1)
        let raw = (open --raw $cur_path)
        if (($raw | describe) != "string") {
            continue
        }
        $all_rels = ($all_rels | append (extract_parent_refs_from_text $raw) | uniq)
        for cand in $local_candidates {
            if (not ($visited | get -o $cand.bname | default false)) and ($raw | str contains $cand.bname) {
                $visited = ($visited | upsert $cand.bname true)
                $pending_paths = ($pending_paths | append $cand.path)
            }
        }
    }
    mut max_up = $default_up
    mut by_up = {}
    for rel in $all_rels {
        let segs = ($rel | str replace -a '\' '/' | split row '/' | where {|s| not ($s | is-empty) })
        let up = ($segs | take while {|s| $s == ".." } | length)
        let rest = ($segs | skip $up)
        if $up > 0 {
            if $up > $max_up { $max_up = $up }
            if not ($rest | is-empty) {
                let first_seg = ($rest | first)
                let k = ($up | into string)
                let cur_list = ($by_up | get -o $k | default [])
                if ($first_seg not-in $cur_list) {
                    $by_up = ($by_up | upsert $k ($cur_list | append $first_seg))
                }
            }
        }
    }
    {max_up: $max_up, by_up: $by_up}
}

def populate_stage_spine [stage_root_exp: string, dir_abs: string, toml_abs: string, toml_name: string, lock_name: string] {
    let ws_root = (detect_workspace_root $dir_abs)
    mut ws_depth = 0
    if not ($ws_root | is-empty) {
        mut p_cur = $dir_abs
        while $p_cur != $ws_root {
            let nxt = ($p_cur | path dirname)
            if ($nxt | is-empty) or ($nxt == $p_cur) { break }
            $p_cur = $nxt
            $ws_depth = $ws_depth + 1
        }
    }
    let default_up = if ($ws_root | is-empty) { 1 } else { 0 }
    let refs = (scan_parent_refs $dir_abs $toml_abs $default_up)
    let target_steps = if $ws_depth > $refs.max_up { $ws_depth } else { $refs.max_up }
    mut chain = [$dir_abs]
    mut cur = $dir_abs
    mut steps = 0
    while $steps < $target_steps {
        let parent = ($cur | path dirname)
        let grand = ($parent | path dirname)
        if ($parent | is-empty) or ($parent == $cur) or ($grand == $parent) {
            break
        }
        $chain = ([$parent] | append $chain)
        $cur = $parent
        $steps = $steps + 1
    }
    let last_idx = (($chain | length) - 1)
    let first_bname = (($chain | first) | path basename)
    let stage_container = ($stage_root_exp | path join "root")
    mkdir $stage_container
    let stage_top = ($stage_container | path join $first_bname)
    let mutex_exact = $"($lock_name).lazybox-lock"
    let mutex_prefix = $"($lock_name).lazybox-lock."
    let dir_mutex_exact = ".lazybox-mise.lazybox-lock"
    let dir_mutex_prefix = ".lazybox-mise.lazybox-lock."
    mut cur_stage = $stage_container
    for step in ($chain | enumerate) {
        let idx = $step.index
        let real_dir = $step.item
        let next_stage_name = ($real_dir | path basename)
        $cur_stage = ($cur_stage | path join $next_stage_name)
        mkdir $cur_stage
        let child_real_bname = if $idx < $last_idx { ($chain | get ($idx + 1) | path basename) } else { "" }
        let up_from_proj = ($last_idx - $idx)
        if ($idx < $last_idx) and ($up_from_proj > $ws_depth) {
            let listed = (try { ls -a $real_dir } catch { null })
            if ($listed != null) and (($listed | length) <= 256) {
                for item in $listed {
                    let bname = ($item.name | path basename)
                    if $bname not-in ["." ".." $child_real_bname] {
                        link_stage_entry $item.name ($cur_stage | path join $bname)
                    }
                }
            } else {
                let up_dist = ($up_from_proj | into string)
                for seg in ($refs.by_up | get -o $up_dist | default []) {
                    if ($seg != $child_real_bname) and ($seg not-in ["." ".."]) {
                        let cand = ($real_dir | path join $seg)
                        if (lex_type $cand) != "" {
                            link_stage_entry $cand ($cur_stage | path join $seg)
                        }
                    }
                }
            }
            continue
        }
        let entries = (ls -a $real_dir)
        for item in $entries {
            let bname = ($item.name | path basename)
            if $bname in ["." ".."] {
                continue
            }
            if $idx == $last_idx {
                if ($bname in [$toml_name $lock_name $mutex_exact $dir_mutex_exact]) or ($bname | str starts-with $mutex_prefix) or ($bname | str starts-with $dir_mutex_prefix) {
                    continue
                }
                if $bname == ".mise" and ((($item.name | path expand) | path type) == "dir") {
                    let stage_dot_mise = ($cur_stage | path join ".mise")
                    mkdir $stage_dot_mise
                    for sub in (ls -a $item.name) {
                        let sb = ($sub.name | path basename)
                        if $sb not-in ["." ".." "locks"] {
                            link_stage_entry $sub.name ($stage_dot_mise | path join $sb)
                        }
                    }
                    continue
                }
            } else if $bname == $child_real_bname {
                continue
            }
            link_stage_entry $item.name ($cur_stage | path join $bname)
        }
    }
    {stage_proj: $cur_stage, stage_top: $stage_top, first_bname: $first_bname, chain_top: ($chain | first)}
}

export def rewrite_staged_lock_paths [raw_lock: string, stage_exp: string, stage_raw: string, dir_abs: string] {
    let stage_slash = ($stage_exp | str replace -a '\' '/')
    let stage_raw_slash = ($stage_raw | str replace -a '\' '/')
    let stage_dq_exp = ($stage_exp | to json | str substring 1..<-1)
    let stage_dq_raw = ($stage_raw | to json | str substring 1..<-1)
    let stage_dq_slash = ($stage_slash | to json | str substring 1..<-1)
    let stage_dq_raw_slash = ($stage_raw_slash | to json | str substring 1..<-1)
    let needles = ([
        $stage_dq_exp
        $stage_dq_raw
        $stage_dq_slash
        $stage_dq_raw_slash
        $stage_exp
        $stage_raw
        $stage_slash
        $stage_raw_slash
    ] | uniq)
    if not ($needles | any {|n| $raw_lock | str contains $n }) {
        return $raw_lock
    }
    let dir_slash = ($dir_abs | str replace -a '\' '/')
    let dq_native = ($dir_abs | to json | str substring 1..<-1)
    let dq_slash = ($dir_slash | to json | str substring 1..<-1)
    let trailing_nl = ($raw_lock | str ends-with "\n")
    let rewritten = (
        $raw_lock
        | lines
        | each {|line|
            if not ($needles | any {|n| $line | str contains $n }) {
                $line
            } else {
                let sq = ($line | parse --regex r#'^(?<pre>\s*[^=]+=\s*)'(?<val>[^']*)'(?<suf>\s*)$'#)
                if not ($sq | is-empty) {
                    let m = $sq.0
                    let v = (
                        $m.val
                        | str replace -a $stage_exp $dir_abs
                        | str replace -a $stage_raw $dir_abs
                        | str replace -a $stage_slash $dir_slash
                        | str replace -a $stage_raw_slash $dir_slash
                    )
                    $"($m.pre)($v | to json)($m.suf)"
                } else {
                    $line
                    | str replace -a $stage_dq_exp $dq_native
                    | str replace -a $stage_dq_raw $dq_native
                    | str replace -a $stage_dq_slash $dq_slash
                    | str replace -a $stage_dq_raw_slash $dq_slash
                    | str replace -a $stage_exp $dq_native
                    | str replace -a $stage_raw $dq_native
                    | str replace -a $stage_slash $dq_slash
                    | str replace -a $stage_raw_slash $dq_slash
                }
            }
        }
        | str join "\n"
    )
    if $trailing_nl { $"($rewritten)\n" } else { $rewritten }
}

def copy_referenced_sidecars [
    src_dir: string,
    toml_name: string,
    lock_name: string,
    dest_dir: string,
    token: string,
    --isolate,
    --state-dir: string = "",
    --trusted,
    --preserve-existing
] {
    let dest_exp = ($dest_dir | path expand)
    let src_exp = ($src_dir | path expand)
    if $dest_exp == $src_exp { return [] }
    let target_lock_abs = (normalize_path ($src_exp | path join $lock_name))
    let extra = (
        (if $isolate { ceiling_env $src_exp } else { {} })
        | merge (if ($state_dir | is-empty) { {} } else { {MISE_STATE_DIR: $state_dir} })
        | merge (if $trusted { {MISE_TRUSTED_CONFIG_PATHS: $src_exp} } else { {} })
    )
    let sc = (do {
        cd $src_exp
        with-env ({
            GITHUB_TOKEN: $token
            MISE_DEFAULT_CONFIG_FILENAME: $toml_name
            MISE_OVERRIDE_CONFIG_FILENAMES: $toml_name
        } | merge $extra) {
            ^mise lock --sidecars --json
        }
    } | complete)
    if $sc.exit_code != 0 {
        error make {msg: $"mise lock --sidecars failed for ($toml_name): ($sc.stderr | str trim)"}
    }
    let entries = ($sc.stdout | from json)
    mut pairs = []
    for entry in $entries {
        let entry_lock = ($entry.lockfile? | default "")
        if ($entry_lock | is-empty) { continue }
        let entry_lock_abs = if ($entry_lock | str starts-with "/") or ($entry_lock =~ '^[A-Za-z]:[\\/]') {
            normalize_path $entry_lock
        } else {
            normalize_path ($src_exp | path join $entry_lock)
        }
        if $entry_lock_abs == $target_lock_abs {
            for raw_rel in ($entry.sidecars? | default []) {
                let rel = if ($raw_rel | str starts-with "/") or ($raw_rel =~ '^[A-Za-z]:[\\/]') {
                    ($raw_rel | path expand) | path relative-to $src_exp
                } else {
                    $raw_rel
                }
                let src = ($src_exp | path join $rel)
                if not ($src | path exists) {
                    error make {msg: $"referenced lockfile sidecar missing at ($src)"}
                }
                let dst = ($dest_exp | path join $rel)
                $pairs = ($pairs | append {src: $src, dst: $dst})
            }
        }
    }
    let uniq_pairs = ($pairs | uniq-by dst)
    if $preserve_existing {
        for p in $uniq_pairs {
            let dt = (lex_type $p.dst)
            if $dt != "" {
                let same = (($dt == "file") and ((lex_type $p.src) == "file") and ((open --raw $p.src) == (open --raw $p.dst)))
                if not $same {
                    error make {msg: $"Refusing to overwrite conflicting sidecar ($p.dst) during output-only lock generation; pass --update or write output to a separate directory"}
                }
            }
        }
        let to_create = ($uniq_pairs | where {|p| (lex_type $p.dst) == "" })
        let copy_err = (try {
            for p in $to_create {
                mkdir ($p.dst | path dirname)
                cp -rf $p.src $p.dst
            }
            null
        } catch {|e| $e.msg })
        if $copy_err != null {
            for p in $to_create { rm -rf $p.dst }
            error make {msg: $copy_err}
        }
        return ($to_create | get dst)
    }
    for p in $uniq_pairs {
        if (lex_type $p.dst) != "" { rm -rf $p.dst }
        mkdir ($p.dst | path dirname)
        cp -rf $p.src $p.dst
    }
    ($uniq_pairs | get dst)
}

def expand_trust_shown_path [raw_p: string, base_dir: string] {
    let trimmed = ($raw_p | str trim)
    let home = ($env.HOME? | default ($env.USERPROFILE? | default ("~" | path expand)))
    let un_tilde = if $trimmed == "~" {
        $home
    } else if ($trimmed | str starts-with "~/") or ($trimmed | str starts-with "~\\") {
        $home | path join ($trimmed | str substring 2..)
    } else {
        $trimmed
    }
    if ($un_tilde | str starts-with "/") or ($un_tilde =~ '^[A-Za-z]:[\\/]') {
        $un_tilde | path expand
    } else {
        ($base_dir | path join $un_tilde) | path expand
    }
}

def verify_source_config_trust [dir_abs: string, toml_name: string, toml_abs: string, token: string] {
    let dir_exp = ($dir_abs | path expand)
    let toml_exp = ($toml_abs | path expand)
    let env_vars = ({
        GITHUB_TOKEN: $token
        MISE_DEFAULT_CONFIG_FILENAME: $toml_name
        MISE_OVERRIDE_CONFIG_FILENAMES: $toml_name
    } | merge (ceiling_env $dir_exp))
    let p_check = (do {
        cd $dir_exp
        with-env ($env_vars | upsert MISE_OVERRIDE_CONFIG_FILENAMES "__none__") { ^mise settings get paranoid }
    } | complete)
    if $p_check.exit_code != 0 {
        error make {msg: $"mise settings get paranoid failed for ($toml_abs): ($p_check.stderr | str trim)"}
    }
    let p_val = ($p_check.stdout | str trim)
    if $p_val not-in ["true" "false"] {
        error make {msg: $"unexpected paranoid setting '($p_val)' for ($toml_abs)"}
    }
    let is_paranoid = ($p_val == "true")
    let doc = (do { cd $dir_exp; with-env $env_vars { ^mise doctor --json } } | complete)
    let parsed = (try { $doc.stdout | from json } catch { null })
    if $parsed != null {
        let ignored = ($parsed | get -o ignored_config_files | default [] | each { path expand })
        if ($toml_exp in $ignored) or ($dir_exp in $ignored) {
            error make {msg: $"Mise config is ignored and cannot be locked: ($toml_abs)"}
        }
    } else if ($doc.stderr =~ 'not trusted') {
        error make {msg: $"Mise config is untrusted: ($toml_abs): ($doc.stderr | str trim)"}
    } else {
        error make {msg: $"mise doctor --json failed for ($toml_abs): ($doc.stderr | str trim)"}
    }
    let cfg = (do { cd $dir_exp; with-env $env_vars { ^mise config ls --json } } | complete)
    if $cfg.exit_code != 0 {
        error make {msg: $"mise config ls failed for ($toml_abs): ($cfg.stderr | str trim)"}
    }
    let loaded = (try { $cfg.stdout | from json } catch { null })
    if ($loaded == null) {
        error make {msg: $"mise config ls returned invalid JSON for ($toml_abs)"}
    }
    let loaded_paths = ($loaded | get -o path | default [] | each { path expand })
    if ($toml_exp not-in $loaded_paths) {
        error make {msg: $"Mise config is ignored and cannot be locked: ($toml_abs)"}
    }
    let shown = (do { cd $dir_exp; with-env $env_vars { ^mise trust --show } } | complete)
    if $shown.exit_code != 0 {
        error make {msg: $"mise trust --show failed for ($toml_abs): ($shown.stderr | str trim)"}
    }
    let matching = (
        $shown.stdout
        | lines
        | each {|l| $l | parse --regex '^(?<p>.+):\s*(?<status>[A-Za-z_]+)\s*$' }
        | flatten
        | where {|row| (expand_trust_shown_path $row.p $dir_exp) in [$toml_exp $dir_exp] }
    )
    let source_trusted = (($matching | is-not-empty) and ($matching | all {|row| $row.status == "trusted" }))
    if $is_paranoid and (not $source_trusted) {
        error make {msg: $"Mise config is untrusted under paranoid mode: ($toml_abs)"}
    }
    {is_paranoid: $is_paranoid, source_trusted: $source_trusted}
}

def build_in_stage [
    stage_dir: string,
    dir_abs: string,
    toml_abs: string,
    toml_name: string,
    mise_lock_abs: string,
    lock_name: string,
    has_tools: bool,
    trust_info: record,
    github_token: string,
    reset: bool
] {
    let stage_root_exp = ($stage_dir | path expand)
    let stage_state = ($stage_root_exp | path join ".mise-state")
    let spine = (populate_stage_spine $stage_root_exp $dir_abs $toml_abs $toml_name $lock_name)
    let stage_proj = $spine.stage_proj
    let stage_top = $spine.stage_top
    let stage_top_raw = ($stage_dir | path join "root" $spine.first_bname)
    let stage_toml = ($stage_proj | path join $toml_name)
    let stage_lock = ($stage_proj | path join $lock_name)
    let stage_env = (
        ({
            MISE_DEFAULT_CONFIG_FILENAME: $toml_name
            MISE_OVERRIDE_CONFIG_FILENAMES: $toml_name
            MISE_STATE_DIR: $stage_state
        } | merge (ceiling_env $stage_proj))
        | merge (if ($trust_info.source_trusted and (not $trust_info.is_paranoid)) { {MISE_TRUSTED_CONFIG_PATHS: $stage_proj} } else { {} })
    )
    cp -f $toml_abs $stage_toml
    if (not $reset) and ($mise_lock_abs | path exists) {
        cp -f $mise_lock_abs $stage_lock
        let src_locks = ($dir_abs | path join ".mise" "locks")
        if ($src_locks | path exists) {
            mkdir ($stage_proj | path join ".mise")
            cp -rf $src_locks ($stage_proj | path join ".mise" "locks")
        }
    }
    run_mise_in_directory $stage_proj $github_token {
        with-env $stage_env {
            if $trust_info.source_trusted and $trust_info.is_paranoid {
                let tr = (do { ^mise trust -q $stage_toml } | complete)
                if $tr.exit_code != 0 {
                    error make {msg: $"mise trust failed for staged config ($stage_toml): ($tr.stderr | str trim)"}
                }
            }
            if $trust_info.source_trusted {
                ^mise lock -y
            } else {
                ^mise lock
            }
        }
        if not ($stage_lock | path exists) {
            if $has_tools {
                error make {msg: $"mise lock did not produce ($stage_lock) for ($toml_name)"}
            }
            "" | save -f $stage_lock
        } else if $has_tools and (((open --raw $stage_lock) | str trim) | is-empty) {
            error make {msg: $"mise lock produced an empty lockfile at ($stage_lock) for ($toml_name)"}
        }
    }
    let rendered_lock = (rewrite_staged_lock_paths (open --raw $stage_lock) $stage_top $stage_top_raw $spine.chain_top)
    $rendered_lock | save --raw -f $stage_lock
    {stage_proj: $stage_proj, stage_lock: $stage_lock, stage_state: $stage_state, trusted_flag: ($trust_info.source_trusted and (not $trust_info.is_paranoid))}
}

def export_dir_mutex_path [dir_exp: string]: nothing -> string {
    (($nu.temp-dir | path expand) | path join "lazybox-locks" ($dir_exp | hash sha256))
}

def dir_has_other_locks [dir_exp: string, target_lock_canon: string]: nothing -> bool {
    (ls -a $dir_exp)
    | any {|x|
        let b = ($x.name | path basename)
        ($b not-in ["." ".." ".mise"]) and (($x.name | path type) == "file") and ((($dir_exp | path join $b)) != $target_lock_canon)
    }
}

def run_lockfile_generation [
    mise_toml: string,
    mise_toml_dir: string,
    mise_lock_path: string,
    lockfile_path: string,
    update_lock: bool,
    real_lockfile_path: string,
    github_token: string,
    reset: bool
] {
    let dir = if ($mise_toml_dir | is-empty) { "." } else { $mise_toml_dir }
    let dir_abs = ($dir | path expand)
    let toml_name = ($mise_toml | path basename)
    let toml_abs = ($dir_abs | path join $toml_name)
    if not ($toml_abs | path exists) {
        error make {msg: $"Mise config file not found: ($toml_abs)"}
    }
    let toml_canon = ($toml_abs | path expand)
    let mise_lock_abs = (normalize_path $mise_lock_path)
    let lock_name = ($mise_lock_abs | path basename)
    let out_abs = if ($lockfile_path | is-empty) { $mise_lock_abs } else { normalize_path $lockfile_path }
    let real_abs = if ($real_lockfile_path | is-empty) { $mise_lock_abs } else { normalize_path $real_lockfile_path }
    mkdir ($out_abs | path dirname)
    let out_dir_exp = (($out_abs | path dirname) | path expand)
    let out_canon = ($out_dir_exp | path join ($out_abs | path basename))
    let out_aliases_toml = ($out_canon == $toml_canon) or (($out_abs | path exists) and (($out_abs | path expand) == $toml_canon))
    if $out_aliases_toml {
        error make {msg: $"Refusing to write lockfile output over source Mise config ($toml_abs)"}
    }
    if $update_lock {
        mkdir ($real_abs | path dirname)
        let real_dir_check = (($real_abs | path dirname) | path expand)
        let real_canon = ($real_dir_check | path join ($real_abs | path basename))
        let real_aliases_toml = ($real_canon == $toml_canon) or (($real_abs | path exists) and (($real_abs | path expand) == $toml_canon))
        if $real_aliases_toml {
            error make {msg: $"Refusing to write lockfile output over source Mise config ($toml_abs)"}
        }
    }
    let has_tools = (((open $toml_abs | get -o tools | default {}) | columns | length) > 0)
    let keep_mise_lock = $update_lock or ($out_abs == $mise_lock_abs)
    let out_in_proj_dir = ($out_dir_exp == $dir_abs)

    if not $keep_mise_lock {
        let trust_info = (verify_source_config_trust $dir_abs $toml_name $toml_abs $github_token)
        let mutex_target = if $out_in_proj_dir { $dir_abs | path join ".lazybox-mise" } else { export_dir_mutex_path $out_dir_exp }
        return (with_lockfile_mutex $mutex_target {
            let preserve_sc = ($out_in_proj_dir or (dir_has_other_locks $out_dir_exp $out_canon))
            let stage_dir = (mktemp -d)
            let built_and_sc = (try {
                let built = (build_in_stage $stage_dir $dir_abs $toml_abs $toml_name $mise_lock_abs $lock_name $has_tools $trust_info $github_token $reset)
                let created_sc = if $preserve_sc {
                    copy_referenced_sidecars $built.stage_proj $toml_name $lock_name $out_dir_exp $github_token --isolate --state-dir=$built.stage_state --trusted=$built.trusted_flag --preserve-existing
                } else {
                    copy_referenced_sidecars $built.stage_proj $toml_name $lock_name $out_dir_exp $github_token --isolate --state-dir=$built.stage_state --trusted=$built.trusted_flag
                }
                {built: $built, created_sc: $created_sc}
            } catch {|e|
                rm -rf $stage_dir
                error make {msg: $e.msg}
            })
            let write_err = (try {
                cp -f $built_and_sc.built.stage_lock $out_abs
                null
            } catch {|e| $e.msg })
            if $write_err != null {
                if $preserve_sc {
                    for c in $built_and_sc.created_sc { rm -rf $c }
                }
                rm -rf $stage_dir
                error make {msg: $write_err}
            }
            rm -rf $stage_dir
            $out_abs
        })
    }

    let trust_info = (verify_source_config_trust $dir_abs $toml_name $toml_abs $github_token)
    with_lockfile_mutex ($dir_abs | path join ".lazybox-mise") {
        let stage_dir = (mktemp -d)
        let stage_root_exp = ($stage_dir | path expand)
        let real_locks_dir = ($dir_abs | path join ".mise" "locks")
        let backup_locks = ($stage_root_exp | path join "backup-locks")
        let prep = (try {
            let had_mise_lock = ($mise_lock_abs | path exists)
            let prev_mise_lock = if $had_mise_lock { open --raw $mise_lock_abs } else { "" }
            let had_out_lock = ($out_in_proj_dir and ($out_abs != $mise_lock_abs) and ($out_abs | path exists))
            let prev_out_lock = if $had_out_lock { open --raw $out_abs } else { "" }
            let had_locks_dir = ($real_locks_dir | path exists)
            if $had_locks_dir {
                cp -rf $real_locks_dir $backup_locks
            }
            let built = (build_in_stage $stage_dir $dir_abs $toml_abs $toml_name $mise_lock_abs $lock_name $has_tools $trust_info $github_token $reset)
            {
                had_mise_lock: $had_mise_lock
                prev_mise_lock: $prev_mise_lock
                had_out_lock: $had_out_lock
                prev_out_lock: $prev_out_lock
                had_locks_dir: $had_locks_dir
                built: $built
            }
        } catch {|e|
            rm -rf $stage_dir
            error make {msg: $e.msg}
        })

        try {
            let _ = (copy_referenced_sidecars $prep.built.stage_proj $toml_name $lock_name $dir_abs $github_token --isolate --state-dir=$prep.built.stage_state --trusted=$prep.built.trusted_flag)
            cp -f $prep.built.stage_lock $mise_lock_abs
            if $out_abs != $mise_lock_abs {
                if not $out_in_proj_dir {
                    with_lockfile_mutex (export_dir_mutex_path $out_dir_exp) {
                        if (dir_has_other_locks $out_dir_exp $out_canon) {
                            let _ = (copy_referenced_sidecars $prep.built.stage_proj $toml_name $lock_name $out_dir_exp $github_token --isolate --state-dir=$prep.built.stage_state --trusted=$prep.built.trusted_flag --preserve-existing)
                        } else {
                            let _ = (copy_referenced_sidecars $prep.built.stage_proj $toml_name $lock_name $out_dir_exp $github_token --isolate --state-dir=$prep.built.stage_state --trusted=$prep.built.trusted_flag)
                        }
                        cp -f $prep.built.stage_lock $out_abs
                    }
                } else {
                    cp -f $prep.built.stage_lock $out_abs
                }
            }
            if $update_lock and ($real_abs != $mise_lock_abs) and ($real_abs != $out_abs) {
                mkdir ($real_abs | path dirname)
                let real_dir_exp = (($real_abs | path dirname) | path expand)
                let real_canon = ($real_dir_exp | path join ($real_abs | path basename))
                if $real_dir_exp != $dir_abs {
                    with_lockfile_mutex (export_dir_mutex_path $real_dir_exp) {
                        if (dir_has_other_locks $real_dir_exp $real_canon) {
                            let _ = (copy_referenced_sidecars $prep.built.stage_proj $toml_name $lock_name $real_dir_exp $github_token --isolate --state-dir=$prep.built.stage_state --trusted=$prep.built.trusted_flag --preserve-existing)
                        } else {
                            let _ = (copy_referenced_sidecars $prep.built.stage_proj $toml_name $lock_name $real_dir_exp $github_token --isolate --state-dir=$prep.built.stage_state --trusted=$prep.built.trusted_flag)
                        }
                        cp -f $prep.built.stage_lock $real_abs
                    }
                } else {
                    cp -f $prep.built.stage_lock $real_abs
                }
            }
        } catch {|e|
            if $prep.had_mise_lock {
                $prep.prev_mise_lock | save --raw -f $mise_lock_abs
            } else {
                rm -f $mise_lock_abs
            }
            if $out_in_proj_dir and ($out_abs != $mise_lock_abs) {
                if $prep.had_out_lock {
                    $prep.prev_out_lock | save --raw -f $out_abs
                } else {
                    rm -f $out_abs
                }
            }
            if $prep.had_locks_dir {
                rm -rf $real_locks_dir
                mkdir ($real_locks_dir | path dirname)
                cp -rf $backup_locks $real_locks_dir
            } else if ($real_locks_dir | path exists) {
                rm -rf $real_locks_dir
            }
            rm -rf $stage_dir
            error make {msg: $e.msg}
        }

        rm -rf $stage_dir
        if $update_lock { $real_abs } else { $out_abs }
    }
}

export def generate_expanded_lockfile [mise_toml: string, lockfile_path: string, update_lock: bool, real_lockfile_path: string, --reset] {
    let mise_toml_dir = ($mise_toml | path dirname)
    let mise_lock_path = (resolve_lockfile_path $mise_toml)
    let github_token = (get_github_token)
    let _ = (verify_github_auth $github_token)

    let written_path = (run_lockfile_generation $mise_toml $mise_toml_dir $mise_lock_path $lockfile_path $update_lock $real_lockfile_path $github_token $reset)
    print $"✅ Generated lockfile: ($written_path)"
}

export def main [
    --mise-toml(-m): string = "./mise.toml"  # Path to mise.toml file
    --output(-o): string = ""  # Output lockfile path (default: mise.lock next to toml)
    --update(-u)  # Write the resulting lock file next to the toml file
    --reset(-r)  # Reset lockfile before running mise lock
] {
    if not ($mise_toml | path exists) {
        print $"❌ Error: mise.toml not found at ($mise_toml)"
        exit 1
    }

    let default_lockfile_path = (resolve_lockfile_path $mise_toml)
    let lockfile_path = if ($output | is-empty) { $default_lockfile_path } else { $output }
    let update_lock = $update or ($output | is-empty)

    if $reset {
        generate_expanded_lockfile $mise_toml $lockfile_path $update_lock $default_lockfile_path --reset
    } else {
        generate_expanded_lockfile $mise_toml $lockfile_path $update_lock $default_lockfile_path
    }
}

export def expand_lockfile_platforms [lockfile_path: string, github_token: string, update_lock: bool, real_lockfile_path: string, reset: bool = false] {
    let mise_toml_dir = ($real_lockfile_path | path dirname)
    let dir = if ($mise_toml_dir | is-empty) { "." } else { $mise_toml_dir }
    let stem = ($real_lockfile_path | path parse | get stem | str trim --left --char '.')
    let candidates = [$"($stem).toml" $".($stem).toml" "mise.toml" ".mise.toml"]
    let found = ($candidates | each {|c| $dir | path join $c } | where {|p| $p | path exists })
    let mise_toml = if ($found | is-empty) { $dir | path join "mise.toml" } else { $found | first }
    let mise_lock_path = (resolve_lockfile_path $mise_toml)
    let _ = (run_lockfile_generation $mise_toml $dir $mise_lock_path $lockfile_path $update_lock $real_lockfile_path $github_token $reset)
}
