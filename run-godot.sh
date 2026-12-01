#!/bin/sh
set -eu

repo_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
cd "$repo_dir"

godot_version=godot@4.7.2-stable
project_dir="$repo_dir/godot4"
cache_dir="$project_dir/.godot"
sky_import="$project_dir/assets/linear_track_sky.jpg.import"
track_source="$project_dir/assets/linear_track.glb"

check_updates() {
    pinned=${godot_version#godot@}
    releases=$(mise ls-remote "godot@${pinned%%.*}") || return $?
    latest=$(printf '%s\n' "$releases" | grep -Ex '[0-9]+(\.[0-9]+)+-stable' | sort -V | tail -n 1)
    if [ -z "$latest" ]; then
        printf 'mise returned no stable Godot %s releases.\n' "${pinned%%.*}" >&2
        return 1
    fi
    if [ "$pinned" = "$latest" ]; then
        printf 'Godot %s is up to date.\n' "$pinned"
    elif printf '%s\n' "$pinned" "$latest" | sort -VC; then
        printf 'Godot update available: %s -> %s\n' "$pinned" "$latest"
    else
        printf 'Pinned Godot %s is newer than the latest release listed by mise (%s).\n' "$pinned" "$latest"
    fi
}

# Keep Godot arguments in order, including its user arguments after -- or ++.
argument_mode=options
unset renderer
for argument do
    shift
    case "$argument_mode:$argument" in
        value:*)
            renderer=$argument
            argument_mode=options
            ;;
        options:--check-updates)
            check_updates
            exit
            ;;
        options:--renderer)
            renderer=
            argument_mode=value
            ;;
        options:--renderer=*)
            renderer=${argument#*=}
            ;;
        options:--|options:++)
            argument_mode=passthrough
            set -- "$@" "$argument"
            ;;
        *)
            set -- "$@" "$argument"
            ;;
    esac
done

if [ "${renderer+x}" ]; then
    case "$renderer" in
        opengl) set -- --rendering-method gl_compatibility --rendering-driver opengl3 "$@" ;;
        vulkan) set -- --rendering-method forward_plus --rendering-driver vulkan "$@" ;;
        *)
            printf '%s\n' '--renderer requires opengl or vulkan.' >&2
            exit 2
            ;;
    esac
fi

sky_cache_ready() {
    [ -f "$sky_import" ] || return 1
    for format in s3tc etc2; do
        cache_path=$(sed -n "s|^path\\.$format=\"res://\\(.*\\)\"$|\\1|p" "$sky_import")
        if [ -z "$cache_path" ] || [ ! -s "$project_dir/$cache_path" ]; then
            return 1
        fi
    done
}

track_cache_path() {
    [ -f "$track_source.import" ] || return 1
    sed -n 's|^path="res://\(\.godot/imported/linear_track\.glb-[0-9a-f]\{32\}\.scn\)"$|\1|p' "$track_source.import"
}

track_cache_ready() {
    [ -n "$1" ] && [ -s "$project_dir/$1" ] || return 1
    md5_file="$project_dir/${1%.scn}.md5"
    [ -s "$md5_file" ] || return 1
    imported_hash=$(sed -n 's/^source_md5="\([0-9a-f]*\)"$/\1/p' "$md5_file") || return 1
    source_hash=$(md5sum < "$track_source") || return 1
    [ "$imported_hash" = "${source_hash%% *}" ]
}

prepare_imports() (
    flock 9
    track_cache=$(track_cache_path) || track_cache=
    if track_cache_ready "$track_cache"; then
        if sky_cache_ready; then
            return 0
        fi
    elif [ -n "$track_cache" ]; then
        # A missing generated scene forces Godot to reimport even if timestamps match.
        rm -f -- "$project_dir/$track_cache" "$project_dir/${track_cache%.scn}.md5"
    fi

    # Godot regenerates missing files but can skip empty ones.
    for cache_path in "$cache_dir"/imported/linear_track_sky.jpg-*.ctex; do
        if [ -f "$cache_path" ] && [ ! -s "$cache_path" ]; then
            rm -f -- "$cache_path"
        fi
    done
    mise exec "$godot_version" -- godot --headless --path "$project_dir" --import
    if ! sky_cache_ready; then
        printf '%s\n' 'Godot failed to import both sky texture formats.' >&2
        exit 1
    fi
    if ! track_cache_ready "$(track_cache_path)"; then
        printf '%s\n' 'Godot failed to import the current linear track model.' >&2
        exit 1
    fi
)

mkdir -p "$cache_dir"
prepare_imports 9>>"$cache_dir/gnoom-import.lock"

exec mise exec "$godot_version" -- godot --path "$project_dir" "$@"
