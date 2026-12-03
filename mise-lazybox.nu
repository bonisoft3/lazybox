#!/usr/bin/env nu

# Generate cross-platform mise lockfile and native tool stubs for all tools
# This is the "lazybox" approach - create stubs for everything in mise.toml

use mise-lockfile.nu [generate_expanded_lockfile, expand_lockfile_platforms, resolve_lockfile_path]
use mise-platform.nu *
use mise-stub.nu [create_tool_stubs, parse_lockfile_and_map_binaries, write_extra_stub_artifacts]

export def main [
    --mise-toml(-m): string = "./mise.toml"  # Path to mise.toml file
    --output-dir(-o): string = ""  # Output directory for stubs
    --update-lock  # Write the resulting lock file next to the toml file
    --force(-f)  # Overwrite existing stubs
    --alpine(-a)  # Generate Alpine-specific .musl.toml variants
] {
    if not ($mise_toml | path exists) {
        print $"❌ Error: mise.toml not found at ($mise_toml)"
        exit 1
    }

    let real_lockfile_path = (resolve_lockfile_path $mise_toml)
    let use_temp_lock = (not $update_lock) and (not ($real_lockfile_path | path exists))
    let temp_lock_dir = if $use_temp_lock { mktemp -d } else { "" }
    let lockfile_path = if $use_temp_lock { $temp_lock_dir | path join ($real_lockfile_path | path basename) } else { $real_lockfile_path }

    let default_output_dir = ($env.HOME | path join ".local/share/mise/stubs")
    let stubs_dir = if ($output_dir | is-empty) { $default_output_dir } else { $output_dir }

    print "🔧 Generating cross-platform mise lockfile and tool stubs..."

    try {
        if $update_lock or $use_temp_lock {
            generate_expanded_lockfile $mise_toml $lockfile_path $update_lock $real_lockfile_path
        }

        let tools_data = (parse_lockfile_and_map_binaries $lockfile_path)
        if $use_temp_lock {
            rm -rf $temp_lock_dir
        }

        if ($tools_data | is-empty) {
            print "⚠️  No tools with platform data found in lockfile."
            return
        }

        ^mkdir -p $stubs_dir
        let created_stubs = (create_tool_stubs $tools_data $stubs_dir $force $alpine)
        write_extra_stub_artifacts $tools_data $stubs_dir $alpine

        print $"\n📦 Created ($created_stubs | length) tool stubs in ($stubs_dir)"
        if ($created_stubs | length) > 0 {
            let stub_names = ($created_stubs | get name | str join ", ")
            print $"   Tools: ($stub_names)"
            print $"\n💡 Add to PATH: export PATH=\"($stubs_dir):$PATH\""
        }
    } catch {|e|
        if $use_temp_lock {
            rm -rf $temp_lock_dir
        }
        error make {msg: $e.msg}
    }
}
