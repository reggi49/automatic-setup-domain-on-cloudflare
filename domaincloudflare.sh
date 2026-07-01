#!/bin/bash

# ============================================
# CLOUDFLARE ALL-IN-ONE AUTOMATION SCRIPT
# 1. Add/Find Domain -> 2. Get Zone ID -> 3. Enable Email Routing -> 4. Route to Worker
# ============================================

# Load environment variables from .env file if it exists
if [ -f .env ]; then
    source .env
fi

# Ensure the API token is loaded
if [ -z "$CLOUDFLARE_API_TOKEN" ]; then
    echo "Error: CLOUDFLARE_API_TOKEN is not set. Please add it to your .env file."
    exit 1
fi

# Ensure the Account ID is loaded
if [ -z "$CLOUDFLARE_ACCOUNT_ID" ]; then
    echo "Error: CLOUDFLARE_ACCOUNT_ID is not set. Please add it to your .env file."
    exit 1
fi

# Configuration
API_TOKEN="$CLOUDFLARE_API_TOKEN"
ACCOUNT_ID="$CLOUDFLARE_ACCOUNT_ID"
WORKER_NAME="cloud-mail"
INPUT_FILE="domains.txt"
LOG_FILE="cloudflare_setup_log.txt"

# Check if domains.txt exists
if [ ! -f "$INPUT_FILE" ]; then
    echo "Error: File $INPUT_FILE not found!"
    exit 1
fi

# Initialize log file
echo "=== Cloudflare Setup Log | $(date) ===" > "$LOG_FILE"
echo "Starting bulk automation process..." | tee -a "$LOG_FILE"
echo "===================================" | tee -a "$LOG_FILE"

# Read file line by line
while IFS= read -r domain || [ -n "$domain" ]; do
    # Skip empty lines
    if [ -z "$domain" ]; then
        continue
    fi

    echo -e "\nProcessing: $domain" | tee -a "$LOG_FILE"
    
    # ---------------------------------------------------------
    # STEP 1: Add Domain OR Get Existing Zone ID
    # ---------------------------------------------------------
    echo "  → Adding domain to Cloudflare..." | tee -a "$LOG_FILE"
    
    create_response=$(curl --silent --request POST \
      --url https://api.cloudflare.com/client/v4/zones \
      --header "Authorization: Bearer $API_TOKEN" \
      --header "Content-Type: application/json" \
      --data '{
        "account": {
          "id": "'"$ACCOUNT_ID"'"
        },
        "name": "'"$domain"'",
        "type": "full"
      }')

    is_success=$(echo "$create_response" | jq -r '.success')
    DOMAIN_STATUS="pending"
    
    if [ "$is_success" != "true" ]; then
        error_msg=$(echo "$create_response" | jq -r '.errors[0].message // "Unknown error"')
        
        # If error because domain already exists, fetch existing Zone ID
        if [[ "$error_msg" == *"already exists"* ]]; then
            echo "  ℹ Domain already exists. Fetching existing Zone ID..." | tee -a "$LOG_FILE"
            
            get_response=$(curl --silent --request GET \
              --url "https://api.cloudflare.com/client/v4/zones?name=$domain" \
              --header "Authorization: Bearer $API_TOKEN" \
              --header "Content-Type: application/json")
            
            ZONE_ID=$(echo "$get_response" | jq -r '.result[0].id')
            DOMAIN_STATUS=$(echo "$get_response" | jq -r '.result[0].status')
            
            if [ -z "$ZONE_ID" ] || [ "$ZONE_ID" == "null" ]; then
                echo "  ⚠ Failed to fetch Zone ID. Skipping..." | tee -a "$LOG_FILE"
                echo "-----------------------------------" | tee -a "$LOG_FILE"
                continue
            fi
            echo "    - Found Zone ID: $ZONE_ID (Status: $DOMAIN_STATUS)" | tee -a "$LOG_FILE"
            
        else
            # If error for other reason, skip this domain
            echo "  ⚠ Failed to add domain: $error_msg" | tee -a "$LOG_FILE"
            echo "-----------------------------------" | tee -a "$LOG_FILE"
            continue
        fi
    else
        # If successfully added as new
        ZONE_ID=$(echo "$create_response" | jq -r '.result.id')
        NS_1=$(echo "$create_response" | jq -r '.result.name_servers[0]')
        NS_2=$(echo "$create_response" | jq -r '.result.name_servers[1]')
        DOMAIN_STATUS="pending"

        echo "  ✓ Domain successfully added!" | tee -a "$LOG_FILE"
        echo "    - Zone ID: $ZONE_ID" | tee -a "$LOG_FILE"
        echo "    - NS: $NS_1, $NS_2" | tee -a "$LOG_FILE"
    fi

    # ---------------------------------------------------------
    # MANUAL CONFIRMATION PAUSE (Only if status is not yet active)
    # ---------------------------------------------------------
    if [ "$DOMAIN_STATUS" != "active" ]; then
        echo -e "\n  ⏸ PAUSED: Please update the Nameservers for $domain at your registrar."
        echo "  Cloudflare requires the domain to be ACTIVE before enabling Email Routing."
        
        while true; do
            read -p "  Have you updated the NS and is it active? (yes/skip): " user_confirm < /dev/tty
            user_confirm=$(echo "$user_confirm" | tr '[:upper:]' '[:lower:]')

            if [ "$user_confirm" = "yes" ]; then
                echo "  → Proceeding with Email Routing setup..." | tee -a "$LOG_FILE"
                break
            elif [ "$user_confirm" = "skip" ]; then
                echo "  ⏭ Skipping Email Routing for $domain." | tee -a "$LOG_FILE"
                break
            else
                echo "  Invalid input. Please type 'yes' or 'skip'."
            fi
        done

        if [ "$user_confirm" = "skip" ]; then
            echo "-----------------------------------" | tee -a "$LOG_FILE"
            continue
        fi
    else
         echo "  ✓ Domain is already ACTIVE. Skipping manual pause." | tee -a "$LOG_FILE"
    fi

    # ---------------------------------------------------------
    # STEP 2: Enable Email Routing
    # ---------------------------------------------------------
    echo "  → Enabling Email Routing..." | tee -a "$LOG_FILE"
    enable_response=$(curl -s -X POST \
      "https://api.cloudflare.com/client/v4/zones/$ZONE_ID/email/routing/enable" \
      -H "Authorization: Bearer $API_TOKEN" \
      -H "Content-Type: application/json" \
      -d "{}")
    
    if echo "$enable_response" | grep -q '"success":true'; then
        echo "  ✓ Email Routing enabled" | tee -a "$LOG_FILE"
    else
        echo "  ⚠ Failed to enable Email Routing. Ensure NS is fully resolved." | tee -a "$LOG_FILE"
    fi

    # ---------------------------------------------------------
    # STEP 3: Setup Catch-all to Worker
    # ---------------------------------------------------------
    echo "  → Waiting 10 seconds for Cloudflare to prepare Email DNS..." | tee -a "$LOG_FILE"
    sleep 10

    echo "  → Setting catch-all to Worker ($WORKER_NAME)..." | tee -a "$LOG_FILE"
    rule_response=$(curl -s -X PUT \
      "https://api.cloudflare.com/client/v4/zones/$ZONE_ID/email/routing/rules/catch_all" \
      -H "Authorization: Bearer $API_TOKEN" \
      -H "Content-Type: application/json" \
      -d "{
        \"enabled\": true,
        \"matchers\": [{\"type\": \"all\"}],
        \"actions\": [{\"type\": \"worker\", \"value\": [\"$WORKER_NAME\"]}]
      }")
    
    if echo "$rule_response" | grep -q '"success":true'; then
        echo "  ✓ Catch-all successfully routed to $WORKER_NAME" | tee -a "$LOG_FILE"
    else
        # Extract the original error message from Cloudflare
        error_detail=$(echo "$rule_response" | jq -r '.errors[0].message // "Unknown error"')
        echo "  ⚠ Failed to set Catch-all rule: $error_detail" | tee -a "$LOG_FILE"
    fi

    echo "-----------------------------------" | tee -a "$LOG_FILE"
    
    sleep 1

done < "$INPUT_FILE"

echo -e "\n✅ Done! All domains have been processed." | tee -a "$LOG_FILE"
echo "Please open the '$LOG_FILE' file to view the complete summary." | tee -a "$LOG_FILE"