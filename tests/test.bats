#!/usr/bin/env bats

# Bats is a testing framework for Bash
# Documentation https://bats-core.readthedocs.io/en/stable/
# Bats libraries documentation https://github.com/ztombol/bats-docs

# For local tests, install bats-core, bats-assert, bats-file, bats-support
# And run this in the add-on root directory:
#   bats ./tests/test.bats
# To exclude release tests:
#   bats ./tests/test.bats --filter-tags '!release'
# For debugging:
#   bats ./tests/test.bats --show-output-of-passing-tests --verbose-run --print-output-on-failure

setup() {
  set -eu -o pipefail

  # Override this variable for your add-on:
  export GITHUB_REPO=ddev/ddev-mongo

  TEST_BREW_PREFIX="$(brew --prefix 2>/dev/null || true)"
  export BATS_LIB_PATH="${BATS_LIB_PATH}:${TEST_BREW_PREFIX}/lib:/usr/lib/bats"
  bats_load_library bats-assert
  bats_load_library bats-file
  bats_load_library bats-support

  export DIR="$(cd "$(dirname "${BATS_TEST_FILENAME}")/.." >/dev/null 2>&1 && pwd)"
  export PROJNAME="test-$(basename "${GITHUB_REPO}")"
  mkdir -p ~/tmp
  export TESTDIR=$(mktemp -d ~/tmp/${PROJNAME}.XXXXXX)
  export DDEV_NONINTERACTIVE=true
  export DDEV_NO_INSTRUMENTATION=true
  export CI=true
  ddev delete -Oy "${PROJNAME}" >/dev/null 2>&1 || true
  cd "${TESTDIR}"
  run ddev config --project-name="${PROJNAME}" --project-tld=ddev.site
  assert_success
  # MongoDB 8 doesn't start on Linux kernel 6.19 through 7.0.13, used by the ubuntu-26.04-arm runner
  # See https://github.com/ddev/ddev-mongo/issues/40
  if [[ "$(uname -m)" == "aarch64" || "$(uname -m)" == "arm64" ]]; then
    run ddev dotenv set .ddev/.env.mongo --mongo-docker-image=mongo:7.0
    assert_success
  fi
  run ddev start -y
  assert_success
}

health_checks() {
  run ddev php -i
  assert_success
  assert_output --partial "mongodb.debug"

  run ddev mongosh 'mongodb://db:db@mongo:27017/test?authSource=admin' --quiet --eval 'JSON.stringify(db.getUsers())'
  assert_success
  assert_output --partial '"ok":1'

  # Check mongo CLI utils availability in the "web" container
  run ddev exec "mongosh 'mongodb://db:db@mongo:27017/test?authSource=admin' --quiet --eval 'JSON.stringify(db.getUsers())'"
  assert_success
  assert_output --partial '"ok":1'
  run ddev exec 'mongodump --version'
  assert_success
  assert_output --partial 'mongodump version:'

  # Start mongo-express profile
  DDEV_DEBUG=true run ddev mongo-express
  assert_success
  assert_output --partial "mongo-express"
  assert_output --partial "FULLURL https://${PROJNAME}.ddev.site:9092"

  run curl -sfI https://${PROJNAME}.ddev.site:9092/db/admin/expArr/system.users
  assert_success
  assert_output --partial "HTTP/2 200"
  assert_output --partial "x-powered-by: Express"

  run bash -c "curl -sf https://${PROJNAME}.ddev.site:9092/db/admin/expArr/system.users | jq -r '.[0].user'"
  assert_success
  assert_output "db"
}

teardown() {
  set -eu -o pipefail
  ddev delete -Oy "${PROJNAME}" >/dev/null 2>&1
  # Persist TESTDIR if running inside GitHub Actions. Useful for uploading test result artifacts
  # See example at https://github.com/ddev/github-action-add-on-test#preserving-artifacts
  if [ -n "${GITHUB_ENV:-}" ]; then
    [ -e "${GITHUB_ENV:-}" ] && echo "TESTDIR=${HOME}/tmp/${PROJNAME}" >> "${GITHUB_ENV}"
  else
    [ "${TESTDIR}" != "" ] && rm -rf "${TESTDIR}"
  fi
}

@test "install from directory" {
  set -eu -o pipefail
  echo "# ddev add-on get ${DIR} with project ${PROJNAME} in $(pwd)" >&3
  run ddev add-on get "${DIR}"
  assert_success
  run ddev restart -y
  assert_success
  health_checks
}

@test "without the router, port 9091 listens on localhost unless bind_all_interfaces is set" {
  set -eu -o pipefail

  # Use a separate global config, to keep the user's own as it is
  export DDEV_XDG_CONFIG_HOME="${TESTDIR}/global"
  run ddev config global --omit-containers=ddev-router
  assert_success

  run ddev add-on get "${DIR}"
  assert_success
  assert_file_contains .ddev/docker-compose.mongo_norouter.yaml " 127.0.0.1:9091:8081"

  run ddev config --bind-all-interfaces
  assert_success
  run ddev add-on get "${DIR}"
  assert_success
  assert_file_contains .ddev/docker-compose.mongo_norouter.yaml " 0.0.0.0:9091:8081"
}

# bats test_tags=release
@test "install from release" {
  set -eu -o pipefail
  echo "# ddev add-on get ${GITHUB_REPO} with project ${PROJNAME} in $(pwd)" >&3
  run ddev add-on get "${GITHUB_REPO}"
  assert_success
  run ddev restart -y
  assert_success
  health_checks
}
