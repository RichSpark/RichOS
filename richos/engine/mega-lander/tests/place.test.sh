#!/usr/bin/env bash
# The app fixture exercises mega-lander/place.py and scripts/lib/place_image.py. The media fixture
# imports skills/richplace/media.py for the real offline FFmpeg path.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
python3 -B "$here/app.test.py" test_only_the_production_session_advertises_drawing test_richplace_codex_images test_richplace_image_protocol test_richplace_shared_files test_richplace_manager_dispatches_and_stu_closes test_richplace_maker_works_only_in_assigned_project test_richplace_render_does_not_block_other_work test_richplace_writers_wait_only_for_matching_output_and_observe_stop
python3 -B "$here/place_media.test.py"
