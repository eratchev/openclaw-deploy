#!/bin/sh
# Register the "Morning briefing" cron job with OpenClaw.
# Runs inside the openclaw container: called by entrypoint.sh on first boot and
# by `make setup-heartbeat` on an existing deployment.
#
# Personal details come from env vars (see .env.example) so nothing about the
# owner is hard-coded:
#   BRIEFING_OWNER_NAME  who the summary is addressed to   (default: "the user")
#   BRIEFING_TIMEZONE    IANA timezone for the 09:00 run    (default: GCAL_USER_TIMEZONE, then UTC)
#   GCAL_ACCOUNTS        calendar account labels to cover  (default: personal)
#   GMAIL_ACCOUNTS       mail account labels to cover      (default: personal)
#   HEARTBEAT_TO         Telegram chat ID to deliver to    (optional)
set -e

# "personal,jobs,work" -> "personal, jobs, work"
human_list() {
    printf '%s' "$1" | sed 's/[[:space:]]*,[[:space:]]*/, /g'
}

owner="${BRIEFING_OWNER_NAME:-the user}"
tz="${BRIEFING_TIMEZONE:-${GCAL_USER_TIMEZONE:-UTC}}"
gcal_accounts=$(human_list "${GCAL_ACCOUNTS:-personal}")
gmail_accounts=$(human_list "${GMAIL_ACCOUNTS:-personal}")

message="Run the morning briefing: check today's full calendar schedule for gcal accounts ${gcal_accounts}. \
Check unread emails from overnight for gmail accounts ${gmail_accounts} (use gmail list --limit 5 per account). \
Compose a concise summary — events today with times, any email action items — and send it to ${owner} via Telegram."

# --announce + --to: deliver the agent's final summary to the Telegram chat.
# Without --announce the output stays in the isolated session and is never sent.
openclaw cron add \
    --name "Morning briefing" \
    --cron "0 9 * * *" \
    --tz "${tz}" \
    --session isolated \
    --announce \
    --model "anthropic/claude-haiku-4-5-20251001" \
    --timeout-seconds 480 \
    --channel telegram \
    ${HEARTBEAT_TO:+--to "${HEARTBEAT_TO}"} \
    --message "${message}"
