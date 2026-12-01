#!/bin/sh
# Builds docs/project-file.md into the binary, where the MCP tool
# project_file_format returns it. A test fails when the two differ, so run this
# after changing the document.
set -e
cd "$(dirname "$0")/.."
out=Sources/KadrCLIKit/MCP/ProjectFileReference.swift
{
    printf '// Generated from docs/project-file.md by Tools/embed-docs.sh. Edit the document, then run the script.\n\n'
    printf 'enum ProjectFileReference {\n    static let markdown = #"""\n'
    cat docs/project-file.md
    printf '"""#\n}\n'
} > "$out"
echo "wrote $out"
