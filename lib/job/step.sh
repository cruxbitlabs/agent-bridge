# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# agent-bridge: runs one step of a job on a macOS/Linux peer, as `<shell> -l step.sh <job dir> <step file>`.
# Works under bash and zsh. Stops at the first failing command (pipes too) and exits with that command's code.
jd=$1
. "$jd/job.env"
. "$jd/env.sh"
cd "$job_wt" || exit 1
step_id=${2##*/}
step_id=${step_id%.sh}
printf '[%s job %s] %s started %s in %s\n' "$job_peer" "$job_name" "$step_id" "$(date '+%Y-%m-%d %H:%M:%S')" "$PWD"
set -e
set -o pipefail
# shellcheck disable=SC1090
. "$2"
