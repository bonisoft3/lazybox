#!/usr/bin/env nu

# Unit test for mise-lazybox.nu functionality
# Creates a test mise.toml and verifies stub generation

use std assert
use mise-core.nu [build_tool_mapping, clean_binary_name, find_executable_files]
use mise-lockfile.nu [current_pid_namespace, generate_expanded_lockfile, resolve_lockfile_path, rewrite_staged_lock_paths, with_lockfile_mutex]
use mise-platform.nu [parse_aqua_platform_preference]
use mise-stub.nu [build_toml_content, build_yq_wrapper_content]

def main [] {
    print "🧪 Running mise-lazybox.nu unit tests..."

    # Setup test environment
    let test_dirs = (setup_test_environment)

    # Run all tests in the test directory
    run_tests_in_directory $test_dirs.test_dir $test_dirs.original_dir

    test_cleanup

    print "✅ All mise-lazybox.nu tests passed!"
}

def run_tests_in_directory [test_dir: string, original_dir: string] {
    cd $test_dir
    print $"🔄 Running tests in isolated directory: ($test_dir)"

    test_mise_toml_creation
    test_lockfile_generation
    test_docker_cli_multiplatform
    test_stub_generation
    test_alpine_variant_generation
    test_regressions $original_dir
    test_integration $original_dir
}

def setup_test_environment [] {
    print "📁 Setting up test environment..."

    # Store original directory before changing
    let original_dir = (pwd)

    # Create temporary test directory
    let test_dir = (mktemp -d)

    # Store both directories in files for cleanup and in the test directory
    cd $test_dir
    $original_dir | save -f original_dir.txt
    $test_dir | save test_dir.txt

    print $"   Test directory: ($test_dir)"
    print $"   Original directory: ($original_dir)"

    # Return both directories as a record
    {test_dir: $test_dir, original_dir: $original_dir}
}

def test_mise_toml_creation [] {
    print "📝 Testing mise.toml creation..."

    # Create test mise.toml with yq, jq, and bat
    let mise_toml_content = '[tools]
yq = "github:mikefarah/yq"
jq = "github:jqlang/jq"
bat = "aqua:sharkdp/bat"
'

    $mise_toml_content | save -f mise.toml

    # Verify file was created
    assert ($"mise.toml" | path exists)

    # Verify content
    let content = (open --raw mise.toml)
    assert ($content | str contains "yq")
    assert ($content | str contains "jq")
    assert ($content | str contains "bat")

    print "   ✓ mise.toml created with test tools"
}

def test_lockfile_generation [] {
    print "🔒 Testing lockfile generation..."

    # Create a mock lockfile since we can't run actual mise install in tests
    let mock_lockfile_content = '[[tools."github:mikefarah/yq"]]
version = "v4.44.2"
backend = "github:mikefarah/yq"

[tools."github:mikefarah/yq".platforms.linux-amd64]
checksum = "sha256:e4c2570249e3993e33ffa44e592b5eee8545bd807bfbeb596c2986d86cb6c85c"
size = 4087934
url = "https://github.com/mikefarah/yq/releases/download/v4.44.2/yq_linux_amd64.tar.gz"

[tools."github:mikefarah/yq".platforms.darwin-arm64]
checksum = "sha256:86f172cd7b8d84f178b20b02df12c772aacb5ffefeecba33af93727b0d3000f2"
size = 3914114
url = "https://github.com/mikefarah/yq/releases/download/v4.44.2/yq_darwin_arm64.tar.gz"

[[tools."github:jqlang/jq"]]
version = "jq-1.8.1"
backend = "github:jqlang/jq"

[tools."github:jqlang/jq".platforms.linux-amd64]
checksum = "sha256:020468de7539ce70ef1bceaf7cde2e8c4f2ca6c3afb84642aabc5c97d9fc2a0d"
size = 2255816
url = "https://github.com/jqlang/jq/releases/download/jq-1.8.1/jq-linux-amd64"

[tools."github:jqlang/jq".platforms.darwin-arm64]
checksum = "sha256:a9fe3ea2f86dfc72f6728417521ec9067b343277152b114f4e98d8cb0e263603"
size = 841408
url = "https://github.com/jqlang/jq/releases/download/jq-1.8.1/jq-macos-arm64"

[[tools."aqua:sharkdp/bat"]]
version = "0.25.0"
backend = "aqua:sharkdp/bat"

[tools."aqua:sharkdp/bat".platforms.linux-amd64]
checksum = "sha256:93f47d76abe328c402ef712e9ac92aa6d5bc84d5adcbcaf0bbc5665e5275a941"
size = 3275963
url = "https://github.com/sharkdp/bat/releases/download/v0.25.0/bat-v0.25.0-x86_64-unknown-linux-musl.tar.gz"

[tools."aqua:sharkdp/bat".platforms.linux-arm64]
checksum = "sha256:ee0f12cf6006a79cf4ccf75d2ddcf9f6ba124644503244b1af909c2f72a2a9f7"
size = 3087818
url = "https://github.com/sharkdp/bat/releases/download/v0.25.0/bat-v0.25.0-aarch64-unknown-linux-musl.tar.gz"

[tools."aqua:sharkdp/bat".platforms.darwin-arm64]
checksum = "sha256:b3ed5a7515545445881f1036f0cc1b708c2b86cbce01c1b4033f38e0cfcc7b3c"
size = 2942334
url = "https://github.com/sharkdp/bat/releases/download/v0.25.0/bat-v0.25.0-aarch64-apple-darwin.tar.gz"
'

    $mock_lockfile_content | save -f mise.lock

    # Verify lockfile was created
    assert ($"mise.lock" | path exists)

    # Verify it contains our test tools
    let lockfile_content = (open --raw mise.lock)
    assert ($lockfile_content | str contains "github:mikefarah/yq")
    assert ($lockfile_content | str contains "github:jqlang/jq")
    assert ($lockfile_content | str contains "aqua:sharkdp/bat")

    print "   ✓ Mock lockfile created with cross-platform data"
}

def test_docker_cli_multiplatform [] {
    print "🔒 Testing mise lockfile integration..."

    let original_dir = (open original_dir.txt | str trim)
    cp ($original_dir | path join "mise-lockfile.nu") .

    let function_exists = try {
        ^nu -c "
            source mise-lockfile.nu
            help generate_expanded_lockfile | ignore
            help expand_lockfile_platforms | ignore
            print 'function_works'
        "
    } catch {
        "function_error"
    }

    assert ($function_exists | str contains "function_works")
    print "   ✓ mise lockfile functions are available"
}

def test_stub_generation [] {
    print "🔨 Testing stub generation..."

    # Create test stubs directory
    let test_stubs_dir = "./test_stubs"
    mkdir $test_stubs_dir

    # Create mock mise shims directory structure for binary mapping
    let mock_mise_dir = "./mock_mise"
    let mock_shims_dir = ($mock_mise_dir | path join "shims")
    let mock_installs_dir = ($mock_mise_dir | path join "installs")

    mkdir $mock_shims_dir
    mkdir $mock_installs_dir

    # Create mock tool installations
    create_mock_tool_install $mock_installs_dir "github_mikefarah_yq" "yq" "v4.44.2"
    create_mock_tool_install $mock_installs_dir "github_jqlang_jq" "jq" "jq-1.8.1"
    create_mock_tool_install $mock_installs_dir "aqua_sharkdp_bat" "bat" "0.25.0"

    # Create mock shims
    create_mock_shim $mock_shims_dir "yq" "github:mikefarah/yq@v4.44.2"
    create_mock_shim $mock_shims_dir "jq" "github:jqlang/jq@jq-1.8.1"
    create_mock_shim $mock_shims_dir "bat" "aqua:sharkdp/bat@0.25.0"

    # Set environment to use our mock mise directory
    with-env {MISE_DATA_DIR: $mock_mise_dir} {
        # Test the core functionality of stub generation by calling mise-lazybox.nu
        # We'll create a minimal version that doesn't require external tools
        let stub_generator_result = (test_stub_generation_core $test_stubs_dir)
        assert $stub_generator_result
    }

    print "   ✓ Stub generation logic tested"
}

def create_mock_tool_install [installs_dir: string, tool_dir: string, binary_name: string, version: string] {
    let tool_path = ($installs_dir | path join $tool_dir)
    let version_path = ($tool_path | path join $version)
    let latest_path = ($tool_path | path join "latest")
    let bin_path = ($version_path | path join "bin")

    mkdir $bin_path

    # Create mock binary
    touch ($bin_path | path join $binary_name)
    chmod +x ($bin_path | path join $binary_name)

    # Create backend file
    $"($tool_dir | str replace "_" ":")" | save -f ($tool_path | path join ".mise.backend")

    # Create latest symlink
    ln -sf $version_path $latest_path
}

def create_mock_shim [shims_dir: string, binary_name: string, tool_spec: string] {
    # Create a mock shim (symlink to a fake mise executable)
    let fake_mise = ($shims_dir | path join "fake_mise")
    touch $fake_mise
    chmod +x $fake_mise

    ln -sf $fake_mise ($shims_dir | path join $binary_name)
}

def test_stub_generation_core [stubs_dir: string] {
    # Test the core logic of generating stubs from parsed lockfile data

    # Mock binary mapping
    let binary_map = {
        "yq": "github:mikefarah/yq@v4.44.2",
        "jq": "github:jqlang/jq@jq-1.8.1",
        "bat": "aqua:sharkdp/bat@0.25.0"
    }

    # Test parsing lockfile for stub data. linux-amd64 carries url_api, as
    # locks do; a stub must not, the http backend rejects the option.
    let tools_data = [
        {
            name: "yq",
            original_name: "yq",
            tool_spec: "github:mikefarah/yq",
            version: "v4.44.2",
            platforms: {
                "linux-amd64": {
                    url: "https://github.com/mikefarah/yq/releases/download/v4.44.2/yq_linux_amd64.tar.gz",
                    url_api: "https://api.github.com/repos/mikefarah/yq/releases/assets/9999999",
                    checksum: "sha256:e4c2570249e3993e33ffa44e592b5eee8545bd807bfbeb596c2986d86cb6c85c",
                    size: 4087934
                },
                "darwin-arm64": {
                    url: "https://github.com/mikefarah/yq/releases/download/v4.44.2/yq_darwin_arm64.tar.gz",
                    checksum: "sha256:86f172cd7b8d84f178b20b02df12c772aacb5ffefeecba33af93727b0d3000f2",
                    size: 3914114
                }
            }
        }
    ]

    # The stub the generator writes; yq keeps its `tool` line, the one binary
    # the bin-line rule leaves to the backend.
    let tool_data = $tools_data.0
    let toml_content = (build_toml_content {clean_name: "yq", original_name: "yq"} $tool_data false)

    if not ($toml_content | str contains "# Auto-generated stub for yq") {
        return false
    }

    if not ($toml_content | str contains $"tool = \"($tool_data.tool_spec)\"") {
        return false
    }

    if not ($toml_content | str contains $"version = \"($tool_data.version)\"") {
        return false
    }

    if not ($toml_content | str contains "platforms.linux-amd64") {
        return false
    }

    if ($toml_content | str contains "url_api") {
        return false
    }

    # Test wrapper script generation
    let wrapper_content = (build_test_wrapper_content "yq" false)

    if not ($wrapper_content | str contains "#!/bin/sh") {
        return false
    }

    if not ($wrapper_content | str contains "mise trust -y -a -q") {
        return false
    }

    true
}

def build_test_wrapper_content [tool_name: string, has_alpine_variant: bool] {
    mut content = "#!/bin/sh\n"
    $content = ($content + "# Get the directory where this script lives\n")
    $content = ($content + "DIR=\"\$(dirname \"\$(readlink -f \"\$0\")\")\" \n")
    $content = ($content + "\n")

    if $has_alpine_variant {
        $content = ($content + "# Check for Alpine and prefer musl variant if available\n")
        $content = ($content + "if [ -f /etc/alpine-release ] && [ -f \"\$DIR/($tool_name).musl.toml\" ]; then\n")
        $content = ($content + "    mise trust -y -a -q .\n")
        $content = ($content + $"    exec mise tool-stub \"\$DIR/($tool_name).musl.toml\" \"\$@\"\n")
        $content = ($content + "else\n")
        $content = ($content + "    mise trust -y -a -q .\n")
        $content = ($content + $"    exec mise tool-stub \"\$DIR/($tool_name).toml\" \"\$@\"\n")
        $content = ($content + "fi\n")
    } else {
        $content = ($content + "# Run mise tool-stub with trusted config\n")
        $content = ($content + "mise trust -y -a -q .\n")
        $content = ($content + $"exec mise tool-stub \"\$DIR/($tool_name).toml\" \"\$@\"\n")
    }

    $content
}

def test_alpine_variant_generation [] {
    print "🏔️  Testing Alpine variant generation..."

    # Test Alpine variant logic with a tool that has musl/gnu differences
    let tool_with_variants = {
        name: "test-tool",
        original_name: "test-tool",
        tool_spec: "test:tool",
        version: "1.0.0",
        platforms: {
            "linux-amd64": {
                url: "https://example.com/tool-x86_64-unknown-linux-musl.tar.gz",
                checksum: "sha256:abc123",
                size: 1000000
            },
            "linux-arm64": {
                url: "https://example.com/tool-aarch64-unknown-linux-gnu.tar.gz",
                checksum: "sha256:def456",
                size: 900000
            }
        }
    }

    # Test Alpine variant detection
    let should_generate = (test_should_generate_alpine_variant $tool_with_variants)
    assert $should_generate

    # Test wrapper content with Alpine variant
    let wrapper_with_alpine = (build_test_wrapper_content "test-tool" true)
    assert ($wrapper_with_alpine | str contains "/etc/alpine-release")
    assert ($wrapper_with_alpine | str contains ".musl.toml")

    print "   ✓ Alpine variant generation logic tested"
}

def test_should_generate_alpine_variant [tool: record] {
    let platforms = ($tool | get platforms? | default {})
    let linux_amd64_data = ($platforms | get linux-amd64? | default {})
    let linux_arm64_data = ($platforms | get linux-arm64? | default {})
    let linux_amd64_url = ($linux_amd64_data | get url? | default "")
    let linux_arm64_url = ($linux_arm64_data | get url? | default "")

    let has_musl_amd64 = ($linux_amd64_url | str contains "musl")
    let has_musl_arm64 = ($linux_arm64_url | str contains "musl")
    let has_gnu_arm64 = ($linux_arm64_url | str contains "gnu")

    # Generate Alpine variant if we have the fallback case
    $has_musl_amd64 and (not $has_musl_arm64) and $has_gnu_arm64
}

def test_regressions [original_dir: string] {
    print "🛡️  Running lazybox regression tests..."

    # Upstream aqua-registry files contain integer replacement keys (`386: i386`) that
    # fail default `from yaml` unless `--key-resolution verbatim` is used.
    let aqua_yaml = "packages:\n  - type: github_release\n    replacements:\n      386: i386\n      linux-musl: linux-gnu\n"
    assert ((parse_aqua_platform_preference $aqua_yaml "linux-amd64") == "gnu")

    # Mise 2026.x writes `.mise.backend.toml` (`short`/`full`) instead of `.mise.backend`.
    let installs_root = "./reg_installs"
    let bat_dir = ($installs_root | path join "aqua-sharkdp-bat")
    let bat_ver = ($bat_dir | path join "0.26.1")
    mkdir ($bat_ver | path join "bin")
    "short = \"bat\"\nfull = \"aqua:sharkdp/bat\"\n" | save -f ($bat_dir | path join ".mise.backend.toml")
    "#!/bin/sh\n" | save -f ($bat_ver | path join "bin" "bat")
    chmod +x ($bat_ver | path join "bin" "bat")
    ln -sf ($bat_ver | path expand) ($bat_dir | path join "latest")

    let jq_dir = ($installs_root | path join "github-jqlang-jq")
    let jq_ver = ($jq_dir | path join "jq-1.8.1")
    mkdir ($jq_ver | path join "bin")
    "{\"short\":\"jq\",\"full\":\"github:jqlang/jq\"}\n" | save -f ($jq_dir | path join ".mise.backend")
    "#!/bin/sh\n" | save -f ($jq_ver | path join "bin" "jq")
    chmod +x ($jq_ver | path join "bin" "jq")
    ln -sf ($jq_ver | path expand) ($jq_dir | path join "latest")

    let mapping = (build_tool_mapping $installs_root)
    assert (($mapping | get bat) == "aqua:sharkdp/bat@0.26.1")
    assert (($mapping | get jq) == "github:jqlang/jq@jq-1.8.1")

    # `wax` parses `[`, `]`, `(`, `)` in interpolated `glob $"($base_path)/**/*"`;
    # `do { cd $base_path; glob "**/*" }` treats `$base_path` literally.
    let special_dir = "./dir [v1] (arm64)/bin"
    mkdir $special_dir
    "#!/bin/sh\n" | save -f ($special_dir | path join "special-bin")
    chmod +x ($special_dir | path join "special-bin")
    "notes" | save -f ($special_dir | path join "readme.txt")
    let found_execs = (find_executable_files "./dir [v1] (arm64)" | each {|f| $f | path basename })
    assert ($found_execs == ["special-bin"])
    assert ((find_executable_files "./missing-[dir]") == [])

    # Strip at most one trailing platform suffix rather than cascading or stripping middle tokens.
    assert ((clean_binary_name "qemu_x86_64_linux_amd64") == "qemu_x86_64")
    assert ((clean_binary_name "tool_arm64_helper_arm64") == "tool_arm64_helper")
    assert ((clean_binary_name "yq_windows_amd64.exe") == "yq.exe")

    # Mise locks `.mise.toml` to `mise.lock` (never `.mise.lock`), and `generate_expanded_lockfile`
    # must honor `$lockfile_path` and `$update_lock`.
    assert ((resolve_lockfile_path "./.mise.toml") == "./mise.lock")
    assert ((resolve_lockfile_path ".mise.toml") == "./mise.lock")

    let dot_dir = (mktemp -d)
    let isolated_dir = (mktemp -d)
    try {
        let trust_paths = ([($dot_dir | path expand) ($isolated_dir | path expand)] | str join (char esep))
        with-env {MISE_TRUSTED_CONFIG_PATHS: $trust_paths} {
            let local_bin = (($dot_dir | path expand) | path join "localtool")
            "#!/bin/sh\n" | save -f $local_bin
            chmod +x $local_bin
            $"[settings]\nlockfile = true\n[tools.\"http:localtool\"]\nversion = \"1.0.0\"\nurl = \"file://($local_bin)\"\n" | save -f ($dot_dir | path join ".mise.toml")

            let custom_lock = ($dot_dir | path join "custom.lock")
            let real_lock = ($dot_dir | path join "mise.lock")
            let bogus_dot_lock = ($dot_dir | path join ".mise.lock")

            generate_expanded_lockfile ($dot_dir | path join ".mise.toml") $custom_lock false $real_lock
            assert ($custom_lock | path exists)
            assert ((open --raw $custom_lock) | str contains "http:localtool")
            assert (not ($real_lock | path exists))
            assert (not ($bogus_dot_lock | path exists))

            generate_expanded_lockfile ($dot_dir | path join ".mise.toml") $real_lock true $real_lock
            assert ($real_lock | path exists)
            assert ((open --raw $real_lock) | str contains "http:localtool")
            assert (not ($bogus_dot_lock | path exists))

            # Selecting `.mise.host.toml` beside `.mise.toml` must lock `.mise.host.toml` into `mise.host.lock`,
            # never leaving `mise.host.lock` empty while touching `mise.lock`.
            let host_bin = (($dot_dir | path expand) | path join "hosttool")
            "#!/bin/sh\n" | save -f $host_bin
            chmod +x $host_bin
            $"[settings]\nlockfile = true\n[tools.\"http:hosttool\"]\nversion = \"2.0.0\"\nurl = \"file://($host_bin)\"\n" | save -f ($dot_dir | path join ".mise.host.toml")
            let host_lock = ($dot_dir | path join "mise.host.lock")
            generate_expanded_lockfile ($dot_dir | path join ".mise.host.toml") $host_lock true $host_lock
            assert ($host_lock | path exists)
            assert ((open --raw $host_lock) | str contains "http:hosttool")
            assert (not ((open --raw $host_lock) | str contains "http:localtool"))

            # Output-only failure (e.g. unwritable/conflicting output parent) must restore
            # the project's pre-existing lockfile or remove a newly created one.
            let prev_host_lock = (open --raw $host_lock)
            let blocker = ($dot_dir | path join "not-a-dir")
            "file\n" | save -f $blocker
            let bad_out = ($blocker | path join "out.lock")
            let failed_existing = (try {
                generate_expanded_lockfile ($dot_dir | path join ".mise.host.toml") $bad_out false $host_lock --reset
                false
            } catch { true })
            assert $failed_existing
            assert ((open --raw $host_lock) == $prev_host_lock)

            rm -f $host_lock
            let isolated_out = ($isolated_dir | path join "isolated-out.lock")
            let sub_parent = ($isolated_dir | path join "workspace")
            let sub_plugins = ($sub_parent | path join "plugins")
            let sub_sibling = ($sub_plugins | path join "pronto")
            let sub_s1 = ($sub_plugins | path join "s1")
            let sub_proj = ($sub_plugins | path join (if $nu.os-info.name == "windows" { "proj_sub" } else { 'proj"quoted' }))
            let sub_tasks = ($sub_proj | path join ".mise" "tasks")
            mkdir ($sub_parent | path join ".git") $sub_sibling $sub_s1 $sub_tasks
            "3.1.4\n" | save -f ($sub_sibling | path join "SIBLING_VER")
            let sib_bin = (($sub_sibling | path expand) | path join "sibtool")
            "#!/bin/sh\n" | save -f $sib_bin
            chmod +x $sib_bin
            let sub_bin = (($sub_proj | path expand) | path join "hosttool")
            "#!/bin/sh\n" | save -f $sub_bin
            chmod +x $sub_bin
            "4.2.0\n" | save -f ($sub_proj | path join "tools.lazybox-lock-helper")
            r##'#!/bin/sh
#MISE tools={"http:tasktool" = {version = "{{ exec(command='cat tools.lazybox-lock-helper') | trim }}", url = "file://{{config_root}}/hosttool"}}
echo ok
'## | save -f ($sub_tasks | path join "my-task")
            chmod +x ($sub_tasks | path join "my-task")
            $"[settings]\nlockfile = true\n[tools.\"http:hosttool\"]\nversion = \"{{ exec\(command='cat ../../plugins/pronto/SIBLING_VER'\) | trim }}\"\nurl = \"file://{{config_root}}/hosttool\"\n[tools.\"http:sibtool\"]\nversion = \"1.0.0\"\nurl = \"file://{{ config_root | dirname }}/pronto/sibtool\"\n" | save -f ($sub_proj | path join ".mise.host.toml")
            let sub_out = ($isolated_dir | path join "sub-out.lock")
            let sub_real = ($sub_proj | path join "mise.host.lock")
            generate_expanded_lockfile ($sub_proj | path join ".mise.host.toml") $sub_out false $sub_real
            let sub_parsed = (open --raw $sub_out | from toml)
            let sub_entry = ($sub_parsed | get tools | get "http:hosttool" | first)
            let sib_entry = ($sub_parsed | get tools | get "http:sibtool" | first)
            let task_entry = ($sub_parsed | get tools | get "http:tasktool" | first)
            assert ($sub_entry.version == "3.1.4")
            assert (($sub_entry | get "platforms.macos-arm64" | get url) == $"file://(($sub_proj | path expand))/hosttool")
            assert (($sib_entry | get "platforms.macos-arm64" | get url) == $"file://(($sub_sibling | path expand))/sibtool")
            assert ($task_entry.version == "4.2.0")
            assert (not ($sub_real | path exists))
            assert ((ls -a $sub_s1 | where {|x| ($x.name | path basename) not-in ["." ".."] }) | is-empty)

            if $nu.os-info.name != "windows" {
                let ind_top = ($isolated_dir | path join "indirect-top")
                let ind_parent = ($ind_top | path join "indirect-parent")
                let ind_proj = ($ind_parent | path join "my-named-proj")
                mkdir $ind_proj
                "6.1.0\n" | save -f ($ind_top | path join "INDIRECT2_VER")
                "#!/bin/sh\ncat ../../INDIRECT2_VER\n" | save -f ($ind_proj | path join "common.sh")
                "#!/bin/sh\nif [ \"$(basename \"$PWD\")\" != \"my-named-proj\" ]; then exit 1; fi\n. ./common.sh\n" | save -f ($ind_proj | path join "version.sh")
                chmod +x ($ind_proj | path join "version.sh") ($ind_proj | path join "common.sh")
                let ind_bin = (($ind_proj | path expand) | path join "indtool")
                "#!/bin/sh\n" | save -f $ind_bin
                chmod +x $ind_bin
                $"[settings]\nlockfile = true\n[tools.\"http:indtool\"]\nversion = \"{{ exec\(command='sh version.sh'\) | trim }}\"\nurl = \"file://{{config_root}}/indtool\"\n" | save -f ($ind_proj | path join ".mise.toml")
                let ind_out = ($isolated_dir | path join "ind-out.lock")
                generate_expanded_lockfile ($ind_proj | path join ".mise.toml") $ind_out true ($ind_proj | path join "mise.lock")
                assert ((((open --raw $ind_out | from toml | get tools | get "http:indtool" | first).version)) == "6.1.0")

                let unlistable_parent = ($isolated_dir | path join "unlistable-parent")
                let shared_files = ($unlistable_parent | path join "shared files")
                let standalone_proj = ($unlistable_parent | path join "standalone")
                mkdir $shared_files $standalone_proj
                "5.0.0\n" | save -f ($shared_files | path join "EXT_VER")
                let st_bin = (($standalone_proj | path expand) | path join "sttool")
                "#!/bin/sh\n" | save -f $st_bin
                chmod +x $st_bin
                r##'
[settings]
lockfile = true
[tools."http:sttool"]
version = "{{ exec(command=\"cat '../shared files/EXT_VER'\") | trim }}"
url = "file://{{config_root}}/sttool"
'## | str trim --left | save -f ($standalone_proj | path join ".mise.toml")
                chmod 0111 $unlistable_parent
                let st_out = ($isolated_dir | path join "standalone-out.lock")
                let st_real = ($standalone_proj | path join "mise.lock")
                try {
                    generate_expanded_lockfile ($standalone_proj | path join ".mise.toml") $st_out false $st_real
                } catch {|e|
                    chmod 0755 $unlistable_parent
                    error make {msg: $e.msg}
                }
                chmod 0755 $unlistable_parent
                assert ((((open --raw $st_out | from toml | get tools | get "http:sttool" | first).version)) == "5.0.0")
            }

            let win_raw = "url = \"file://C:\\\\Temp\\\\stage\\\\root\\\\repo\\\\plugins\\\\broker\\\\tool.exe\"\n"
            let win_rewritten = (rewrite_staged_lock_paths $win_raw 'C:\Temp\stage\root\repo' 'C:\Temp\stage\root\repo' 'C:\work\my "app"')
            assert ((($win_rewritten | from toml).url) == 'file://C:\work\my "app"\plugins\broker\tool.exe')

            let stale_spaced_dir = ($isolated_dir | path join "dir with spaces")
            mkdir $stale_spaced_dir
            let stale_target = ($stale_spaced_dir | path join "stale target.lock")
            let stale_lck = $"($stale_target).lazybox-lock"
            let ns_info = (current_pid_namespace)
            if $ns_info.known {
                ({ns: $ns_info.id, ns_known: true, pid: 99999999} | to json -r) | save --raw -f $stale_lck
                let reclaimed = (with_lockfile_mutex $stale_target { "ok" })
                assert ($reclaimed == "ok")
                assert (not ($stale_lck | path exists))
                ({ns: $ns_info.id, ns_known: true, pid: $nu.pid, start_id: "reused:0"} | to json -r) | save --raw -f $stale_lck
                let reused_reclaimed = (with_lockfile_mutex --max-attempts 2 $stale_target { "ok-reused" })
                assert ($reused_reclaimed == "ok-reused")
                assert (not ($stale_lck | path exists))
            }
            ({ns: "unknown:1", ns_known: false, pid: 99999999} | to json -r) | save --raw -f $stale_lck
            let unknown_refused = (try {
                with_lockfile_mutex --max-attempts 2 $stale_target { "bad" }
                false
            } catch {|e|
                $e.msg | str contains "Timed out waiting for lockfile mutex"
            })
            rm -f $stale_lck
            assert $unknown_refused
            if $nu.os-info.name != "windows" {
                let ln_dir = ((which ln | first).path | path dirname)
                let no_host_ns = (with-env {PATH: []} { current_pid_namespace })
                assert (($no_host_ns | describe -d).type == "record")
                let ln_only_ok = (with-env {PATH: [$ln_dir]} {
                    with_lockfile_mutex $stale_target { "ok-no-hostname" }
                })
                assert ($ln_only_ok == "ok-no-hostname")
            }
            mkdir $stale_lck
            let dir_rejected = (try {
                with_lockfile_mutex $stale_target { "bad" }
                false
            } catch {|e|
                $e.msg | str contains "unexpected type dir"
            })
            rm -rf $stale_lck
            assert $dir_rejected

            let above_ws_parent = ($isolated_dir | path join "above-ws")
            let ext_shared = ($above_ws_parent | path join "ext-shared")
            let git_proj = ($above_ws_parent | path join "git-proj")
            mkdir $ext_shared ($git_proj | path join ".git")
            "7.3.1\n" | save -f ($ext_shared | path join "WS_VER")
            let gp_bin = (($git_proj | path expand) | path join "gptool")
            "#!/bin/sh\n" | save -f $gp_bin
            if $nu.os-info.name != "windows" { chmod +x $gp_bin }
            $"[settings]\nlockfile = true\n[tools.\"http:gptool\"]\nversion = \"{{ exec\(command='cat ../ext-shared/WS_VER'\) | trim }}\"\nurl = \"file://{{config_root}}/gptool\"\n" | save -f ($git_proj | path join ".mise.toml")
            let gp_out = ($isolated_dir | path join "gp-out.lock")
            generate_expanded_lockfile ($git_proj | path join ".mise.toml") $gp_out false ($git_proj | path join "mise.lock")
            assert ((((open --raw $gp_out | from toml | get tools | get "http:gptool" | first).version)) == "7.3.1")

            "2.0.0\n" | save -f ($dot_dir | path join "HOST_VER")
            $"[settings]\nlockfile = true\n[tools.\"http:hosttool\"]\nversion = \"{{ exec\(command='cat HOST_VER'\) | trim }}\"\nurl = \"file://{{config_root}}/hosttool\"\n" | save -f ($dot_dir | path join ".mise.host.toml")
            if $nu.os-info.name != "windows" { chmod 0555 $dot_dir }
            generate_expanded_lockfile ($dot_dir | path join ".mise.host.toml") $isolated_out false $host_lock
            generate_expanded_lockfile ($dot_dir | path join ".mise.host.toml") $isolated_out false $host_lock
            if $nu.os-info.name != "windows" { chmod 0755 $dot_dir }
            assert ($isolated_out | path exists)
            assert ((open --raw $isolated_out) | str contains 'version = "2.0.0"')
            assert ((open --raw $isolated_out) | str contains $"file://(($dot_dir | path expand))/hosttool")
            assert (not ($host_lock | path exists))
            [
                {update: true, out: $host_lock}
                {update: true, out: ($isolated_dir | path join "second-out.lock")}
                {update: false, out: $isolated_out}
            ] | par-each {|job|
                generate_expanded_lockfile ($dot_dir | path join ".mise.host.toml") $job.out $job.update $host_lock
            } | ignore
            assert ($host_lock | path exists)
            assert ((open --raw $host_lock) | str contains 'version = "2.0.0"')

            let failed_absent = (try {
                rm -f $host_lock
                generate_expanded_lockfile ($dot_dir | path join ".mise.host.toml") $bad_out false $host_lock
                false
            } catch { true })
            assert $failed_absent
            assert (not ($host_lock | path exists))
        }

        let host_toml = ($dot_dir | path join ".mise.host.toml")
        let host_lock = ($dot_dir | path join "mise.host.lock")
        let isolated_out = ($isolated_dir | path join "isolated-out.lock")
        let untrusted_state = ($isolated_dir | path join "untrusted-state")
        let untrusted_data = ($isolated_dir | path join "untrusted-data")
        let untrusted_cfg = ($isolated_dir | path join "untrusted-cfg")
        let untrusted_sys = ($isolated_dir | path join "untrusted-sys")
        let global_cfg = ($untrusted_cfg | path join "config.toml")
        mkdir $untrusted_cfg $untrusted_data $untrusted_sys
        with-env {CI: null, CONTINUOUS_INTEGRATION: null, GITHUB_ACTIONS: null, MISE_SYSTEM_DIR: $untrusted_sys, MISE_GLOBAL_CONFIG_FILE: $global_cfg, MISE_CONFIG_DIR: $untrusted_cfg, MISE_STATE_DIR: $untrusted_state, MISE_DATA_DIR: $untrusted_data, MISE_TRUSTED_CONFIG_PATHS: null, MISE_YES: null, MISE_CEILING_PATHS: (($dot_dir | path expand) | path dirname)} {
            let untrusted_refused = (try {
                generate_expanded_lockfile $host_toml $isolated_out false $host_lock
                false
            } catch {|e|
                $e.msg | str contains "untrusted"
            })
            assert $untrusted_refused
        }
        let state_dir = ($isolated_dir | path join "mise-state")
        let data_dir = ($isolated_dir | path join "mise-data")
        with-env {CI: null, CONTINUOUS_INTEGRATION: null, GITHUB_ACTIONS: null, MISE_SYSTEM_DIR: $untrusted_sys, MISE_GLOBAL_CONFIG_FILE: $global_cfg, MISE_CONFIG_DIR: $untrusted_cfg, MISE_STATE_DIR: $state_dir, MISE_DATA_DIR: $data_dir, MISE_TRUSTED_CONFIG_PATHS: null, MISE_YES: null, MISE_CEILING_PATHS: (($dot_dir | path expand) | path dirname)} {
            do { cd $dot_dir; ^mise trust --ignore $host_toml } | complete | ignore
            let ignored_failed = (try {
                generate_expanded_lockfile $host_toml $isolated_out false $host_lock
                false
            } catch {|e|
                $e.msg | str contains "ignored"
            })
            assert $ignored_failed
        }
        let paranoid_state = ($isolated_dir | path join "paranoid-state")
        let paranoid_data = ($isolated_dir | path join "paranoid-data")
        with-env {CI: null, CONTINUOUS_INTEGRATION: null, GITHUB_ACTIONS: null, MISE_SYSTEM_DIR: $untrusted_sys, MISE_GLOBAL_CONFIG_FILE: $global_cfg, MISE_CONFIG_DIR: $untrusted_cfg, MISE_STATE_DIR: $paranoid_state, MISE_DATA_DIR: $paranoid_data, MISE_TRUSTED_CONFIG_PATHS: null, MISE_YES: null, MISE_PARANOID: "1", MISE_CEILING_PATHS: (($dot_dir | path expand) | path dirname)} {
            let paranoid_untrusted = (try {
                generate_expanded_lockfile $host_toml $isolated_out false $host_lock
                false
            } catch {|e|
                $e.msg | str contains "untrusted"
            })
            assert $paranoid_untrusted
            do { cd $dot_dir; ^mise trust $host_toml } | complete | ignore
            generate_expanded_lockfile $host_toml $isolated_out false $host_lock
            assert ($isolated_out | path exists)
        }
        let fake_home = ($isolated_dir | path join "fake-home")
        let home_proj = ($fake_home | path join "home-proj")
        let home_state = ($isolated_dir | path join "home-state")
        let home_data = ($isolated_dir | path join "home-data")
        mkdir $home_proj
        "8.0.0\n" | save -f ($home_proj | path join "HVER")
        let h_bin = (($home_proj | path expand) | path join "htool")
        "#!/bin/sh\n" | save -f $h_bin
        if $nu.os-info.name != "windows" { chmod +x $h_bin }
        let home_toml = ($home_proj | path join ".mise.toml")
        $"[settings]\nlockfile = true\n[tools.\"http:htool\"]\nversion = \"{{ exec\(command='cat HVER'\) | trim }}\"\nurl = \"file://{{config_root}}/htool\"\n" | save -f $home_toml
        let home_out = ($isolated_dir | path join "home-out.lock")
        with-env {CI: null, CONTINUOUS_INTEGRATION: null, GITHUB_ACTIONS: null, HOME: ($fake_home | path expand), USERPROFILE: ($fake_home | path expand), MISE_SYSTEM_DIR: $untrusted_sys, MISE_GLOBAL_CONFIG_FILE: $global_cfg, MISE_CONFIG_DIR: $untrusted_cfg, MISE_STATE_DIR: $home_state, MISE_DATA_DIR: $home_data, MISE_TRUSTED_CONFIG_PATHS: null, MISE_YES: null, MISE_CEILING_PATHS: (($home_proj | path expand) | path dirname)} {
            do { cd $home_proj; ^mise trust $home_toml } | complete | ignore
            generate_expanded_lockfile $home_toml $home_out false ($home_proj | path join "mise.lock")
            assert ((((open --raw $home_out | from toml | get tools | get "http:htool" | first).version)) == "8.0.0")
        }
        if $nu.os-info.name != "windows" {
            let fake_bin = ($isolated_dir | path join "fake-bin")
            mkdir $fake_bin
            "#!/bin/sh\nif [ \"$1\" = \"settings\" ]; then exit 2; fi\nexit 0\n" | save -f ($fake_bin | path join "mise")
            chmod +x ($fake_bin | path join "mise")
            let cur_p = if (($env.PATH | describe) == "string") { $env.PATH | split row (char esep) } else { $env.PATH }
            let closed_on_settings_err = (with-env {PATH: ([$fake_bin ...$cur_p])} {
                try {
                    generate_expanded_lockfile $host_toml $isolated_out false $host_lock
                    false
                } catch {|e|
                    $e.msg | str contains "mise settings get paranoid failed"
                }
            })
            assert $closed_on_settings_err

            let sc_proj = ($isolated_dir | path join "sc-proj")
            mkdir ($sc_proj | path join ".mise" "locks")
            "[tools]\nfoo = \"1.0.0\"\n" | save -f ($sc_proj | path join ".mise.toml")
            "old-sidecar\n" | save --raw -f ($sc_proj | path join ".mise" "locks" "sub.lock")
            r##'#!/bin/sh
case "$1" in
  settings) printf 'false\n' ;;
  doctor) printf '{"ignored_config_files":[]}\n' ;;
  config) printf '[{"path":"%s/.mise.toml"}]\n' "$PWD" ;;
  trust) printf '%s/.mise.toml: trusted\n' "$PWD" ;;
  lock)
    if [ "$2" = "--sidecars" ]; then
      printf '[{"lockfile":"mise.lock","sidecars":[".mise/locks/sub.lock"]}]\n'
    else
      mkdir -p .mise/locks
      printf 'new-sidecar\n' > .mise/locks/sub.lock
      printf 'new-lock\n' > mise.lock
    fi
    ;;
esac
'## | save --raw -f ($fake_bin | path join "mise")
            chmod +x ($fake_bin | path join "mise")
            let sc_alt = ($sc_proj | path join "alt.lock")
            let sc_refused = (with-env {PATH: ([$fake_bin ...$cur_p])} {
                try {
                    generate_expanded_lockfile ($sc_proj | path join ".mise.toml") $sc_alt false ($sc_proj | path join "mise.lock")
                    false
                } catch {|e|
                    $e.msg | str contains "Refusing to overwrite conflicting sidecar"
                }
            })
            assert $sc_refused
            assert ((open --raw ($sc_proj | path join ".mise" "locks" "sub.lock")) == "old-sidecar\n")
            assert (not ($sc_alt | path exists))
            "new-sidecar\n" | save --raw -f ($sc_proj | path join ".mise" "locks" "sub.lock")
            with-env {PATH: ([$fake_bin ...$cur_p])} {
                generate_expanded_lockfile ($sc_proj | path join ".mise.toml") $sc_alt false ($sc_proj | path join "mise.lock")
            }
            assert ($sc_alt | path exists)
            let alias_refused = (with-env {PATH: ([$fake_bin ...$cur_p])} {
                try {
                    generate_expanded_lockfile ($sc_proj | path join ".mise.toml") ($sc_proj | path join ".mise.toml") false ($sc_proj | path join "mise.lock")
                    false
                } catch {|e|
                    $e.msg | str contains "Refusing to write lockfile output over source Mise config"
                }
            })
            assert $alias_refused
            assert ((open --raw ($sc_proj | path join ".mise.toml")) | str contains 'foo = "1.0.0"')
            let shared_exp = ($isolated_dir | path join "shared-exports")
            mkdir ($shared_exp | path join ".mise" "locks")
            "existing-a\n" | save --raw -f ($shared_exp | path join "a.lock")
            "sidecar-a\n" | save --raw -f ($shared_exp | path join ".mise" "locks" "sub.lock")
            let shared_refused = (with-env {PATH: ([$fake_bin ...$cur_p])} {
                try {
                    generate_expanded_lockfile ($sc_proj | path join ".mise.toml") ($shared_exp | path join "b.lock") false ($sc_proj | path join "mise.lock")
                    false
                } catch {|e|
                    $e.msg | str contains "Refusing to overwrite conflicting sidecar"
                }
            })
            assert $shared_refused
            assert ((open --raw ($shared_exp | path join ".mise" "locks" "sub.lock")) == "sidecar-a\n")
            assert (not (($shared_exp | path join "b.lock") | path exists))
        }
    } catch {|e|
        rm -rf $dot_dir $isolated_dir
        error make {msg: $e.msg}
    }
    rm -rf $dot_dir $isolated_dir

    # Windows stubs only append `.exe` when `clean_name` has no extension.
    let win_tool = {
        tool_spec: "github:mikefarah/yq",
        version: "v4.52.5",
        platforms: {
            "windows-x64": {
                url: "https://example.com/yq.zip",
                checksum: "sha256:1234"
            }
        }
    }
    let yq_win_toml = (build_toml_content {clean_name: "yq", original_name: "yq"} $win_tool false)
    assert ($yq_win_toml | str contains 'bin = "yq.exe"')
    let py_win_toml = (build_toml_content {clean_name: "python3.13", original_name: "python3.13"} $win_tool false)
    assert ($py_win_toml | str contains 'bin = "python3.13.exe"')
    for scripted in ["install-man-page.sh", "helper.cmd", "helper.bat", "helper.ps1", "helper.com", "tool.exe"] {
        let scripted_toml = (build_toml_content {clean_name: $scripted, original_name: $scripted} $win_tool false)
        assert (not ($scripted_toml | str contains $"($scripted).exe"))
    }

    # `yq` wrapper must quote `$DIR` paths containing spaces.
    let spaced_prefix = "./prefix with spaces"
    let spaced_bin = ($spaced_prefix | path join "bin")
    let spaced_libexec = ($spaced_prefix | path join "libexec")
    mkdir $spaced_bin $spaced_libexec
    "# stub toml\n" | save -f ($spaced_bin | path join "yq.toml")
    (build_yq_wrapper_content) | save -f ($spaced_bin | path join "yq")
    chmod +x ($spaced_bin | path join "yq")
    "#!/bin/sh\nif [ \"$1\" = \"tool-stub\" ]; then printf '%s\\n' \"$2\"; fi\n" | save -f ($spaced_libexec | path join "lazy-mise")
    chmod +x ($spaced_libexec | path join "lazy-mise")
    let yq_stub_target = (^/bin/sh ($spaced_bin | path join "yq") --version | str trim)
    assert ($yq_stub_target | str contains "prefix with spaces/bin/yq_")
    assert ($yq_stub_target | path exists)
    if $nu.os-info.name != "windows" {
        chmod 0555 $spaced_bin
        let ro_ok = (do { ^/bin/sh ($spaced_bin | path join "yq") --version } | complete)
        let ro_enforced = (try { "x" | save -f ($spaced_bin | path join ".ro_probe"); false } catch { true })
        chmod 0755 $spaced_bin
        rm -f ($spaced_bin | path join ".ro_probe")
        assert ($ro_ok.exit_code == 0)
        "# updated toml\n" | save -f ($spaced_bin | path join "yq.toml")
        if $ro_enforced {
            chmod 0555 $spaced_bin
            let ro_stale = (do { ^/bin/sh ($spaced_bin | path join "yq") --version } | complete)
            chmod 0755 $spaced_bin
            assert ($ro_stale.exit_code != 0)
        }
        # Missing yq.toml fails refresh even when running as root in container CI.
        rm -f ($spaced_bin | path join "yq.toml") $yq_stub_target
        let missing_fail = (do { ^/bin/sh ($spaced_bin | path join "yq") --version } | complete)
        assert ($missing_fail.exit_code != 0)
    }

    print "   ✓ All lazybox regression tests passed"
}

def test_integration [original_dir: string] {
    print "🔗 Testing integration with mise-lazybox.nu..."

    # Copy the module files to our test directory instead of changing directories
    try {
        let modules = ["mise-platform.nu", "mise-lockfile.nu"]
        for module in $modules {
            let source = ($original_dir | path join $module)
            if ($source | path exists) {
                cp $source .
                print $"   ✓ Copied ($module) to test directory"
            }
        }

        # Now test importing modules from current (test) directory
        use mise-platform.nu *
        let test_platform = (get_platform_definitions "test:tool")
        assert (($test_platform | length) > 0)
        print "   ✓ mise-platform.nu imported and working"

        print "   ✅ Integration test completed (all modules imported successfully)"

    } catch {|e|
        print $"   ❌ Integration test failed: ($e.msg)"
        assert false
    }
}

def test_cleanup [] {
    print "🧹 Cleaning up test environment..."

    # Read test directory path and cleanup
    if ("test_dir.txt" | path exists) {
        let test_dir = (open test_dir.txt | str trim)
        cd ..
        rm -rf $test_dir
        print "   ✓ Test directory cleaned up"
    }
}
