#!/bin/sh
# Xcode Cloud: runs after cloning.
# 1. Writes the git-ignored Supabase config from workflow environment variables
#    (Xcode Cloud › Workflow › Environment: SUPABASE_HOST, SUPABASE_PUBLISHABLE_KEY — publishable key only).
# 2. On the crew-testflight branch, writes Config/Crew.xcconfig so the build is the private crew flavor
#    (BuildFlavor.isCrew). Every other branch builds the public App Store app. Optional env: CREW_JOIN_CODE.
set -eu
cd "$CI_PRIMARY_REPOSITORY_PATH"

if [ "${CI_BRANCH:-}" = "crew-testflight" ]; then
  printf 'CREW_SWIFT_FLAGS = CREW_BUILD\nCREW_PLIST_DEFINES = CREW_BUILD=1\nAPP_ICON_NAME = AppIcon-Crew\nCREW_JOIN_CODE = %s\n' "${CREW_JOIN_CODE:-}" > Config/Crew.xcconfig
  echo "Building the crew flavor"
else
  rm -f Config/Crew.xcconfig
  echo "Building the public flavor"
fi

if [ -z "${SUPABASE_HOST:-}" ] || [ -z "${SUPABASE_PUBLISHABLE_KEY:-}" ]; then
  echo "warning: SUPABASE_HOST / SUPABASE_PUBLISHABLE_KEY not set; the build will run in demo mode" >&2
  exit 0
fi
for config in Debug Staging Release; do
  printf 'SUPABASE_HOST = %s\nSUPABASE_PUBLISHABLE_KEY = %s\n' "$SUPABASE_HOST" "$SUPABASE_PUBLISHABLE_KEY" > "Config/Secrets.$config.xcconfig"
done
echo "Wrote Supabase config for $SUPABASE_HOST"
