#!/bin/bash
# Developer-only offline installer. Supply the two previously downloaded archives.
set -euo pipefail
if [[ $# != 2 ]]; then
    echo "Usage: $0 LaMa-CoreML-800-fp32.zip RF-DETR-Nano-CoreML.zip" >&2
    exit 2
fi
verify() {
    local actual
    actual=$(/usr/bin/shasum -a 256 "$1" | /usr/bin/awk '{print $1}')
    [[ "$actual" == "$2" ]] || { echo "Model checksum mismatch: $1" >&2; exit 1; }
}
verify "$1" b57b8451a1a86c00aea52d75230fb5f49d3076eec67403192758c9d2b59c0e69
verify "$2" 3cac3793b97aa88d5f79290afee24ba86e30da65e884933e3f8b0ba077ec48b4
stage=$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/rawflow-portrait.XXXXXX")
trap '/bin/rm -rf "$stage"' EXIT
/usr/bin/unzip -oq "$1" -d "$stage"
/usr/bin/unzip -oq "$2" -d "$stage"
/usr/bin/xcrun coremlcompiler compile "$stage/LaMa.mlpackage" "$stage"
/usr/bin/xcrun coremlcompiler compile "$stage/rfdetr_n_coco.mlpackage" "$stage"
for folder in "$HOME/Library/Application Support/RawFlow/Models" "$HOME/Library/Containers/com.rawflow.app/Data/Library/Application Support/RawFlow/Models"; do
    /bin/mkdir -p "$folder"
    for name in LaMa.mlmodelc rfdetr_n_coco.mlmodelc; do
        if [[ -e "$folder/$name" ]]; then
            echo "Keeping existing $folder/$name"
        else
            /usr/bin/ditto "$stage/$name" "$folder/$name"
            echo "Installed $folder/$name"
        fi
    done
done
