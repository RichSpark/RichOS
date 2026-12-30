#!/usr/bin/env bash
# Exercise the active receipt guard in mega-lander/place.py via the app service.
# The separate ledger and timeline tests import skills/richplace/media.py.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
python3 -B "$here/app.test.py" test_richplace_awake_time_survives_sleep_revisions_and_restart test_richplace_receipts_follow_the_assignment_across_a_change test_richplace_one_editor_checks_actual_files_before_completion test_richplace_review_cannot_skip_dissent_or_assert_playback_with_a_flag test_richplace_first_view_and_design_survive_a_failed_encode
python3 -B "$here/place_media.test.py"
