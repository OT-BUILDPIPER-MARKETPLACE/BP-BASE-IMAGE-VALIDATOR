#!/bin/bash

source /opt/buildpiper/shell-functions/functions.sh
source /opt/buildpiper/shell-functions/log-functions.sh
source /opt/buildpiper/shell-functions/str-functions.sh
source /opt/buildpiper/shell-functions/file-functions.sh
source /opt/buildpiper/shell-functions/aws-functions.sh
source /opt/buildpiper/shell-functions/docker-functions.sh

# ===========================================================================
# Events: same shape as the Python steps -> EVENT: {status, reason, message}
# (Only records and displays what happens; the task logic below is unchanged.)
# ===========================================================================
EVENT_NAMES=()
declare -A EVENT_STATUS EVENT_REASON EVENT_MESSAGE
ERROR_EVENTS=()

# addEvent <EVENT_NAME> <Successful|Failed|Skipped> <Reason> <Message>
addEvent() {
    [[ -z "${EVENT_STATUS[$1]+set}" ]] && EVENT_NAMES+=("$1")
    EVENT_STATUS[$1]="$2"
    EVENT_REASON[$1]="$3"
    EVENT_MESSAGE[$1]="$4"
}

addErrorEvent() {
    ERROR_EVENTS+=("$1")
}

# Grid table, same layout as Python tabulate(tablefmt="grid")
printGridTable() {
    local -n _headers=$1
    local -n _rows=$2              # fields of each row joined with $'\x1f'
    local cols=${#_headers[@]} i row
    local -a widths fields

    for ((i = 0; i < cols; i++)); do widths[i]=${#_headers[i]}; done
    for row in "${_rows[@]}"; do
        IFS=$'\x1f' read -r -a fields <<< "$row"
        for ((i = 0; i < cols; i++)); do
            (( ${#fields[i]} > widths[i] )) && widths[i]=${#fields[i]}
        done
    done

    _line() {
        local out="+" w
        for w in "${widths[@]}"; do
            out+=$(printf '%*s' $((w + 2)) '' | tr ' ' "$1")+
        done
        echo "$out"
    }
    _cells() {
        local -a c=("$@")
        local out="|"
        for ((i = 0; i < cols; i++)); do
            out+=$(printf ' %-*s |' "${widths[i]}" "${c[i]}")
        done
        echo "$out"
    }

    _line "-"
    _cells "${_headers[@]}"
    _line "="
    for row in "${_rows[@]}"; do
        IFS=$'\x1f' read -r -a fields <<< "$row"
        _cells "${fields[@]}"
        _line "-"
    done
}

printEventsTable() {
    local -a headers=("Event" "Status" "Reason" "Message") rows=()
    local name
    echo ""
    if (( ${#EVENT_NAMES[@]} > 0 )); then
        for name in "${EVENT_NAMES[@]}"; do
            rows+=("${name}"$'\x1f'"${EVENT_STATUS[$name]}"$'\x1f'"${EVENT_REASON[$name]}"$'\x1f'"${EVENT_MESSAGE[$name]}")
        done
        printGridTable headers rows
    fi
    if (( ${#ERROR_EVENTS[@]} > 0 )); then
        local -a eheaders=("Error") erows=("${ERROR_EVENTS[@]}")
        echo ""
        echo "Errors:"
        printGridTable eheaders erows
    fi
    echo ""
}

jsonEscape() {
    local s="$1"
    s=${s//\\/\\\\}; s=${s//\"/\\\"}
    s=${s//$'\n'/\\n}; s=${s//$'\r'/\\r}; s=${s//$'\t'/\\t}
    printf '%s' "$s"
}

# Writes {"status", "events", "error_events"} for the UI, like all_result
writeEventsOutput() {
    local status_text="$1" file first name
    if [ -z "${GLOBAL_TASK_ID}" ]; then
        logWarningMessage "> GLOBAL_TASK_ID not set; events output file not written"
        return 0
    fi
    file="/bp/execution_dir/${GLOBAL_TASK_ID}/${ACTIVITY_SUB_TASK_CODE,,}_output.json"
    {
        printf '{\n  "status": "%s",\n  "events": {' "$(jsonEscape "$status_text")"
        first=1
        for name in "${EVENT_NAMES[@]}"; do
            (( first )) || printf ','
            first=0
            printf '\n    "%s": {"status": "%s", "reason": "%s", "message": "%s"}' \
                "$(jsonEscape "$name")" "$(jsonEscape "${EVENT_STATUS[$name]}")" \
                "$(jsonEscape "${EVENT_REASON[$name]}")" "$(jsonEscape "${EVENT_MESSAGE[$name]}")"
        done
        printf '\n  },\n  "error_events": ['
        first=1
        for name in "${ERROR_EVENTS[@]}"; do
            (( first )) || printf ','
            first=0
            printf '\n    "%s"' "$(jsonEscape "$name")"
        done
        printf '\n  ]\n}\n'
    } > "$file" \
        && logInfoMessage "> Events written to ${file}" \
        || logWarningMessage "> Could not write events file ${file}"
}

# Called right before every saveTaskStatus: prints the summary, writes events
showSummary() {
    local task_status="$1"
    logInfoMessage "> Writing output files..."
    # Display only: any recorded error marks the run as failed in the summary.
    # The status passed to saveTaskStatus is not changed.
    if [ "${task_status}" = "0" ] && (( ${#ERROR_EVENTS[@]} == 0 )); then
        logInfoMessage "> Base image validation completed successfully!"
        writeEventsOutput "SUCCESS"
    else
        logErrorMessage "> Base image validation failed!"
        writeEventsOutput "FAILED"
    fi
    printEventsTable
}

# ===========================================================================
# Main (original flow)
# ===========================================================================
CODEBASE_LOCATION="${WORKSPACE}/${CODEBASE_DIR}"
logInfoMessage "> Activity Sub Task Code: ${ACTIVITY_SUB_TASK_CODE}"
logInfoMessage "> I'll do processing at [${CODEBASE_LOCATION}]"
sleep "${SLEEP_DURATION}"

if [ -d "reports" ]; then
    true
else
    mkdir reports
fi

# --- Codebase ---------------------------------------------------------------
if [ ! -d "${CODEBASE_LOCATION}" ]; then
    logErrorMessage "> Codebase location does not exist: ${CODEBASE_LOCATION}"
    TASK_STATUS=$?
    logInfoMessage "  [Codebase] Check WORKSPACE / CODEBASE_DIR and that the clone step ran before this step."
    addEvent "CODEBASE_CHECK" "Failed" "CodebaseNotFound" "Codebase location does not exist: ${CODEBASE_LOCATION}"
    addErrorEvent "Codebase directory not found. Check WORKSPACE / CODEBASE_DIR and the clone step."
    showSummary "${TASK_STATUS}"
    saveTaskStatus "${TASK_STATUS}" "${ACTIVITY_SUB_TASK_CODE}"
    exit 0
fi

cd "${CODEBASE_LOCATION}"

if [ "$(ls -A "${CODEBASE_LOCATION}")" ]; then
    logInfoMessage "> Codebase directory has content."
    addEvent "CODEBASE_CHECK" "Successful" "CodebaseFound" "Codebase found at ${CODEBASE_LOCATION}"
else
    logErrorMessage "> Codebase directory is empty: ${CODEBASE_LOCATION}"
    TASK_STATUS=$?
    addEvent "CODEBASE_CHECK" "Failed" "CodebaseEmpty" "Codebase directory is empty: ${CODEBASE_LOCATION}"
    addErrorEvent "Codebase directory is empty. Check that the clone step fetched the repository."
fi

# --- Dockerfile -------------------------------------------------------------
RAW_PATH=$(getDockerfilePath)

# Clean the returned path
if [[ -n "$RAW_PATH" && "$RAW_PATH" == *:* ]]; then
    FILE="${RAW_PATH%%:*}"
    DIR="${RAW_PATH#*:}"
    DOCKERFILE_PATH="${DIR}/${FILE}"
    logInfoMessage "> Dockerfile path: ${DOCKERFILE_PATH}"
else
    DOCKERFILE_PATH="$RAW_PATH"
    logInfoMessage "> Dockerfile path: ${DOCKERFILE_PATH}"
fi
addEvent "DOCKERFILE_DETECTION" "Successful" "DockerfilePathResolved" "Dockerfile path: ${DOCKERFILE_PATH}"

# --- Base image -------------------------------------------------------------
result=$(getLineForAString "$DOCKERFILE_PATH" FROM)

logInfoMessage "> FROM lines found in Dockerfile: [${result}]"

# Consider the Dockerfiles with multi-stage builds.
# In this case, the last one is considered as base image.
base_image=$(getBaseImageFromFilteredDockerfile "$result")

logInfoMessage "> Base image extracted: ${base_image}"


if [ -z "$base_image" ]; then
    logErrorMessage "> Base image could not be determined from ${DOCKERFILE_PATH}."
    logInfoMessage "  [Base Image] Check that the Dockerfile has a valid FROM line."
    TASK_STATUS=1
    addEvent "BASE_IMAGE_EXTRACTION" "Failed" "BaseImageNotFound" "Base image could not be determined from ${DOCKERFILE_PATH}"
    addErrorEvent "No usable FROM line found in the Dockerfile."
    showSummary "${TASK_STATUS}"
    saveTaskStatus ${TASK_STATUS} ${ACTIVITY_SUB_TASK_CODE}
    exit 1
fi
addEvent "BASE_IMAGE_EXTRACTION" "Successful" "BaseImageExtracted" "Base image is ${base_image}"

# --- Whitelist --------------------------------------------------------------
if [ -z "$WHITELIST_IMAGES_NAME" ]; then
    logErrorMessage "> WHITELIST_IMAGES_NAME is empty or not configured."
    logInfoMessage "  [Whitelist] Set WHITELIST_IMAGES_NAME to a comma-separated list, e.g. ubuntu:24.04,alpine:latest,node:20"
    TASK_STATUS=1
    addEvent "WHITELIST_VALIDATION" "Failed" "WhitelistNotConfigured" "WHITELIST_IMAGES_NAME is empty or not configured"
    addErrorEvent "No whitelisted images configured. Set WHITELIST_IMAGES_NAME."
    showSummary "${TASK_STATUS}"
    saveTaskStatus ${TASK_STATUS} ${ACTIVITY_SUB_TASK_CODE}
    exit 1
fi

#WHITELIST_IMAGES_NAME="ubuntu:24.04,alpine:latest,node:20,python:3.12"

if [ -n "$base_image" ]; then
    logInfoMessage "> The base image is: ${base_image}"
    logInfoMessage "> Whitelisted images: ${WHITELIST_IMAGES_NAME}"
    textExistsInALine "$base_image" "${WHITELIST_IMAGES_NAME}"
    if [ $? -eq 0 ]; then
        logInfoMessage "> Image is whitelisted: ${base_image}"
        addEvent "WHITELIST_VALIDATION" "Successful" "ImageWhitelisted" "${base_image} is in the whitelist"

        	if [ "$BASE_IMAGE_SHA_VULNERABILITIES" = "true" ]; then
                if [ -n "$SCAN_SEVERITY" ]; then
                        logInfoMessage "> CVE scan: ENABLED (severity: ${SCAN_SEVERITY})"
                        logInfoMessage "  [CVE Scan] To change the reported severities, update SCAN_SEVERITY."
                        logInfoMessage "> Scanning for CVEs in base image: ${base_image}"

                        docker-scout cves "$base_image" --only-severity "$SCAN_SEVERITY" | tee scout.txt
                        SCOUT_EXIT=${PIPESTATUS[0]}

                        echo "Package,Severity,CVE" > reports/scout.csv

                        awk '
                        /^pkg:/ {pkg=$0}
                        /^[[:space:]]*✗/ {
                            sev=$2
                            cve=$3
                            print pkg "," sev "," cve
                        }
                        ' scout.txt >> reports/scout.csv

                        # Summary of what was found (display only)
                        CVE_TOTAL=$(( $(wc -l < reports/scout.csv) - 1 ))
                        CVE_SUMMARY=$(awk -F, 'NR > 1 {c[$2]++} END {for (s in c) printf "%s%s: %d", (n++ ? ", " : ""), s, c[s]}' reports/scout.csv)

                        if [ "${SCOUT_EXIT}" -eq 0 ]; then
                            logInfoMessage "> CVE scan completed. Found ${CVE_TOTAL} vulnerabilities${CVE_SUMMARY:+ (${CVE_SUMMARY})}"
                            addEvent "CVE_SCAN" "Successful" "ScanCompleted" "Found ${CVE_TOTAL} vulnerabilities in ${base_image}${CVE_SUMMARY:+ (${CVE_SUMMARY})}"
                            addEvent "REPORT_GENERATION" "Successful" "ReportGenerated" "reports/scout.csv created with ${CVE_TOTAL} entries"
                        else
                            logErrorMessage "> docker-scout exited with code ${SCOUT_EXIT}; the report may be incomplete."
                            logInfoMessage "  [CVE Scan] Check the image name, registry access and the Docker Scout login (DOCKER_SCOUT_HUB_USER / DOCKER_SCOUT_HUB_PASSWORD)."
                            addEvent "CVE_SCAN" "Failed" "ScoutCommandFailed" "docker-scout exited with code ${SCOUT_EXIT} for ${base_image}"
                            addErrorEvent "docker-scout could not scan ${base_image}. See the log above for the Scout error."
                        fi

                    if [ -n "${GLOBAL_TASK_ID}" ]; then
                        cp -rf reports/* "/bp/execution_dir/${GLOBAL_TASK_ID}/"
                        logInfoMessage "> Copied reports to /bp/execution_dir/${GLOBAL_TASK_ID}/"
                        TASK_STATUS=$?
                        addEvent "REPORT_PUBLISH" "Successful" "ReportsCopied" "Reports copied to /bp/execution_dir/${GLOBAL_TASK_ID}/"
                    else
                        logWarningMessage "> GLOBAL_TASK_ID not set; skipping UI copy"
                        addEvent "REPORT_PUBLISH" "Skipped" "GlobalTaskIdNotSet" "GLOBAL_TASK_ID not set; reports not copied for the UI"
                    fi

                else
                    logErrorMessage "> SCAN_SEVERITY is not set. Skipping CVE scan."
                    logInfoMessage "  [CVE Scan] Set SCAN_SEVERITY, e.g. 'critical,high'."
                    TASK_STATUS=1
                    addEvent "CVE_SCAN" "Failed" "SeverityNotSet" "SCAN_SEVERITY is not set, so the CVE scan did not run"
                    addErrorEvent "SCAN_SEVERITY is not set. Set it, e.g. 'critical,high'."
                fi
            else
                logWarningMessage "> CVE scan: DISABLED. Skipping CVE scan for base image: ${base_image}; scan report is not generated."
                logInfoMessage "  [CVE Scan] To enable it, set BASE_IMAGE_SHA_VULNERABILITIES to 'true' and set SCAN_SEVERITY."
                TASK_STATUS=0
                addEvent "CVE_SCAN" "Skipped" "ScanDisabled" "BASE_IMAGE_SHA_VULNERABILITIES is not 'true'"
            fi

    else
        logErrorMessage "> Image is not whitelisted: ${base_image}"
        logWarningMessage "> Because the image is not whitelisted, the CVE scan for ${base_image} is skipped and no scan report is generated."
        logInfoMessage "  [Whitelist] To allow it, add '${base_image}' to WHITELIST_IMAGES_NAME, or use an image from the list."
        TASK_STATUS=1
        addEvent "WHITELIST_VALIDATION" "Failed" "ImageNotWhitelisted" "Image is not whitelisted: ${base_image}"
        addEvent "CVE_SCAN" "Skipped" "ImageNotWhitelisted" "CVE scan skipped because ${base_image} is not whitelisted"
        addErrorEvent "Base image ${base_image} is not in WHITELIST_IMAGES_NAME."
    fi
fi

showSummary "${TASK_STATUS}"
saveTaskStatus ${TASK_STATUS} ${ACTIVITY_SUB_TASK_CODE}