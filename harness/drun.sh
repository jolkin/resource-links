# drun_to SECONDS NAME -- <docker run args...>
# Runs `docker run --rm --name NAME <args>` with a hard timeout that `docker kill`s the
# CONTAINER (killing only the client leaves the container running at full CPU -- the zombie
# bug). Returns the run's exit code; 137 indicates it was killed at the timeout.
drun_to() {
  local secs="$1" name="$2"; shift 2
  docker rm -f "$name" >/dev/null 2>&1   # clear any stale container of this name
  docker run --rm --name "$name" "$@" &
  local dpid=$!
  ( sleep "$secs"; docker kill "$name" >/dev/null 2>&1 ) &
  local killer=$!
  wait "$dpid" 2>/dev/null; local rc=$?
  kill "$killer" >/dev/null 2>&1        # cancel killer if the run finished on its own
  wait "$killer" 2>/dev/null
  return $rc
}
