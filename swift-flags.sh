# Sourced by build.sh and test.sh. Sets SWIFT_FLAGS.
#
# Some Macs' Command Line Tools still have a module.modulemap from an older install next to the
# current bridging.modulemap. Both define SwiftBridging, which breaks `import Foundation`.
# This overlay hides the stale file from the compiler without touching the system, and is
# harmless once the stale file is gone.

mkdir -p build
: > build/empty.modulemap
cat > build/overlay.yaml <<EOF
{
  "version": 0,
  "case-sensitive": "false",
  "roots": [{
    "name": "/Library/Developer/CommandLineTools/usr/include/swift",
    "type": "directory",
    "contents": [{
      "name": "module.modulemap",
      "type": "file",
      "external-contents": "$PWD/build/empty.modulemap"
    }]
  }]
}
EOF

SWIFT_FLAGS=(
    -swift-version 5
    -vfsoverlay build/overlay.yaml
    -Xcc -ivfsoverlay -Xcc build/overlay.yaml
    -module-cache-path build/modules
)
