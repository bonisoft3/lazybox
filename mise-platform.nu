#!/usr/bin/env nu

# Platform detection and preference logic for mise tools
# Handles aqua registry preferences and Alpine/musl detection

export def main [
    tool_spec: string  # Tool specification (e.g., "aqua:casey/just")
    --platform(-p): string = ""  # Platform to check (linux-amd64, darwin-arm64, etc.)
] {
    if ($platform | is-empty) {
        let all_platforms = (get_platform_definitions $tool_spec)
        $all_platforms | table
    } else {
        let preference = (get_platform_preference $tool_spec $platform)
        print $"Platform preference for ($tool_spec) on ($platform): ($preference)"
    }
}

# Get platform definitions with aqua-aware ordering
export def get_platform_definitions [tool: string] {
    # Get platform patterns with aqua-aware ordering for Linux platforms
    let is_aqua_tool = ($tool | str starts-with "aqua:")
    let tool_name = if $is_aqua_tool { ($tool | str replace "aqua:" "") } else { "" }

    # For aqua tools, check preferences and reorder linux patterns accordingly
    let linux_amd64_patterns = if $is_aqua_tool {
        let aqua_preference = (get_aqua_platform_preference $tool_name "linux-amd64")
        if ($aqua_preference == "gnu") {
            ["x86_64-unknown-linux-gnu", "x86_64-unknown-linux-musl", "linux-amd64", "x86_64-linux", "linux_amd64", "Linux-x86_64", "linux.amd64", "linux-x86_64"]
        } else {
            ["x86_64-unknown-linux-musl", "x86_64-unknown-linux-gnu", "linux-amd64", "x86_64-linux", "linux_amd64", "Linux-x86_64", "linux.amd64", "linux-x86_64"]
        }
    } else {
        ["x86_64-unknown-linux-musl", "x86_64-unknown-linux-gnu", "linux-amd64", "x86_64-linux", "linux_amd64", "Linux-x86_64", "linux.amd64", "linux-x86_64"]
    }

    let linux_arm64_patterns = if $is_aqua_tool {
        let aqua_preference = (get_aqua_platform_preference $tool_name "linux-arm64")
        if ($aqua_preference == "gnu") {
            ["aarch64-unknown-linux-gnu", "aarch64-unknown-linux-musl", "linux-arm64", "aarch64-linux", "linux_arm64", "Linux-aarch64", "linux.arm64", "linux-aarch64"]
        } else {
            ["aarch64-unknown-linux-musl", "aarch64-unknown-linux-gnu", "linux-arm64", "aarch64-linux", "linux_arm64", "Linux-aarch64", "linux.arm64", "linux-aarch64"]
        }
    } else {
        ["aarch64-unknown-linux-musl", "aarch64-unknown-linux-gnu", "linux-arm64", "aarch64-linux", "linux_arm64", "Linux-aarch64", "linux.arm64", "linux-aarch64"]
    }

    [
        {name: "linux-amd64", patterns: ($linux_amd64_patterns | append ["Linux_x86_64", "Linux-x86_64"])},
        {name: "linux-arm64", patterns: ($linux_arm64_patterns | append ["Linux_arm64", "Linux-arm64"])},
        {name: "darwin-amd64", patterns: ["x86_64-apple-darwin", "Darwin-x86_64", "darwin-amd64", "darwin_amd64", "Darwin_x86_64"]},
        {name: "darwin-arm64", patterns: ["aarch64-apple-darwin", "darwin-arm64", "macos-arm64", "darwin_arm64", "Darwin-arm64", "darwin-aarch64", "Darwin_arm64"]},
        {name: "windows-amd64", patterns: ["x86_64-pc-windows-msvc", "windows-amd64", "win64", "windows_amd64", "Windows-x86_64", "Windows_x86_64"]}
    ]
}

# Get platform preference (gnu vs musl) for a specific tool and platform
export def get_platform_preference [tool_spec: string, platform: string] {
    if ($tool_spec | str starts-with "aqua:") {
        let tool_name = ($tool_spec | str replace "aqua:" "")
        get_aqua_platform_preference $tool_name $platform
    } else {
        "musl"  # Default preference for non-aqua tools
    }
}

# Get platform preference from aqua registry (gnu vs musl)
export def get_aqua_platform_preference [tool_name: string, platform: string] {
    if (resolve_aqua_target $platform) == null {
        return "musl"
    }

    let registry_url = $"https://raw.githubusercontent.com/aquaproj/aqua-registry/main/pkgs/($tool_name)/registry.yaml"

    let registry_yaml = try {
        ^curl -sL $registry_url
    } catch {
        return "musl"
    }

    parse_aqua_platform_preference $registry_yaml $platform
}

def resolve_aqua_target [platform: string] {
    let parts = ($platform | split row "-")
    if ($parts | length) != 2 {
        return null
    }

    let goos = match $parts.0 {
        "linux" => "linux",
        "darwin" => "darwin",
        "windows" => "windows",
        _ => { return null }
    }

    let goarch = match $parts.1 {
        "amd64" => "amd64",
        "arm64" => "arm64",
        _ => { return null }
    }

    {goos: $goos, goarch: $goarch}
}

export def parse_aqua_platform_preference [registry_yaml: string, platform: string] {
    let target = (resolve_aqua_target $platform)
    if $target == null {
        return "musl"
    }
    let goos = $target.goos
    let goarch = $target.goarch

    if ($registry_yaml | str trim | is-empty) {
        return "musl"
    }

    # `386: i386` in upstream aqua-registry replacements is an integer YAML key unless verbatim.
    let registry_data = try {
        ($registry_yaml | from yaml --key-resolution verbatim)
    } catch {
        return "musl"
    }

    if ($registry_data == null) or (($registry_data | describe -d).type != "record") {
        return "musl"
    }

    let packages = ($registry_data | get packages? | default [])
    if ($packages | is-empty) {
        return "musl"
    }

    for package in $packages {
        if ($package | describe -d).type != "record" {
            continue
        }
        let overrides = ($package | get overrides? | default [])
        for override in $overrides {
            if ($override | describe -d).type != "record" {
                continue
            }
            let override_goos = ($override | get goos? | default "")
            let override_goarch = ($override | get goarch? | default "")

            let matches = if ($override_goos != "") and ($override_goarch != "") {
                ($override_goos == $goos) and ($override_goarch == $goarch)
            } else if ($override_goos != "") {
                ($override_goos == $goos)
            } else if ($override_goarch != "") {
                ($override_goarch == $goarch)
            } else {
                false
            }

            if $matches {
                let asset = ($override | get asset? | default "" | into string)
                if ($asset | str contains "gnu") {
                    return "gnu"
                }

                let override_replacements = ($override | get replacements? | default {})
                if ($override_replacements | describe -d).type == "record" {
                    for repl_key in ($override_replacements | columns) {
                        let repl_value = ($override_replacements | get $repl_key | into string)
                        if ($repl_value | str contains "gnu") {
                            return "gnu"
                        }
                    }
                }
            }
        }

        let replacements = ($package | get replacements? | default {})
        if ($replacements | describe -d).type == "record" {
            for replacement_key in ($replacements | columns) {
                let replacement_value = ($replacements | get $replacement_key | into string)
                if ($replacement_key | str contains "musl") and ($replacement_value | str contains "gnu") {
                    return "gnu"
                }
            }
        }
    }

    "musl"
}


# Generate Alpine variant of platform data.
#
# On Alpine, mise reports its platform as plain `linux-arm64` / `linux-x64`
# (no `-musl` suffix), so `mise tool-stub` matches `[platforms.linux-arm64]`
# and ignores the more specific `[platforms.linux-arm64-musl]`. To make
# `.musl.toml` unambiguously musl-flavored, override the canonical
# `linux-{arm64,x64}` URLs with their musl counterparts:
#   - if upstream ships an arm64-musl asset → linux-arm64 = linux-arm64-musl
#   - else if upstream ships an x64-musl asset → linux-arm64 = linux-x64-musl
#     (Alpine arm64 falls back to x64-musl via qemu)
#   - if upstream ships an x64-musl asset → linux-x64 = linux-x64-musl
#
# "Has musl asset" is detected by `musl` appearing in the lockfile URL —
# mise lock encodes the asset filename, which contains `musl` for real
# musl variants. When upstream only has gnu (e.g., hyperfine arm64),
# `mise lock` fills the `-musl` slot with the gnu URL as a fallback,
# which we treat as "no real musl variant" so the x64 fallback wins.
export def generate_alpine_platform_data [tool_data: record] {
    let platforms = ($tool_data | get platforms? | default {})

    let arm64_musl = ($platforms | get linux-arm64-musl? | default {})
    let x64_musl   = ($platforms | get linux-x64-musl?   | default {})

    let arm64_musl_is_real = ($arm64_musl | get url? | default "" | str contains "musl")
    let x64_musl_is_real   = ($x64_musl   | get url? | default "" | str contains "musl")

    mut alpine_platforms = $platforms

    if $arm64_musl_is_real {
        $alpine_platforms = ($alpine_platforms | upsert linux-arm64 $arm64_musl)
    } else if $x64_musl_is_real {
        $alpine_platforms = ($alpine_platforms | upsert linux-arm64 $x64_musl)
    }

    if $x64_musl_is_real {
        $alpine_platforms = ($alpine_platforms | upsert linux-x64 $x64_musl)
    }

    $tool_data | upsert platforms $alpine_platforms
}