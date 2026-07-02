#!/bin/bash

# ============================================
# CLOUDFLARE BULK AUTOMATION SCRIPT (TWO-PHASE)
# PHASE 1: Add all domains & Fetch Zone IDs
# -> PAUSE FOR NS UPDATE <-
# PHASE 2: Enable Email Routing & Worker for all
# ============================================

# Load environment variables
if [ -f .env ]; then
    source .env
fi

if [ -z "$CLOUDFLARE_API_TOKEN" ] || [ -z "$CLOUDFLARE_ACCOUNT_ID" ]; then
    echo "Error: CLOUDFLARE_API_TOKEN or CLOUDFLARE_ACCOUNT_ID is missing in .env file."
    exit 1
fi

API_TOKEN="$CLOUDFLARE_API_TOKEN"
ACCOUNT_ID="$CLOUDFLARE_ACCOUNT_ID"
WORKER_NAME="cloud-mail"
INPUT_FILE="domains.txt"
LOG_FILE="cloudflare_setup_log.txt"
TMP_FILE="cf_state.tmp" # File sementara untuk menyimpan Zone ID

if [ ! -f "$INPUT_FILE" ]; then
    echo "Error: File $INPUT_FILE not found!"
    exit 1
fi

echo "=== Cloudflare Setup Log | $(date) ===" > "$LOG_FILE"
> "$TMP_FILE" # Bersihkan file sementara jika ada sisa eksekusi sebelumnya

# =========================================================
# PHASE 1: ADD ALL DOMAINS
# =========================================================
echo "===================================" | tee -a "$LOG_FILE"
echo "PHASE 1: ADDING DOMAINS TO CLOUDFLARE" | tee -a "$LOG_FILE"
echo "===================================" | tee -a "$LOG_FILE"

while IFS= read -r domain || [ -n "$domain" ]; do
    if [ -z "$domain" ]; then continue; fi

    echo -e "\nProcessing: $domain" | tee -a "$LOG_FILE"
    echo "  → Adding domain to Cloudflare..." | tee -a "$LOG_FILE"
    
    create_response=$(curl --silent --request POST \
      --url https://api.cloudflare.com/client/v4/zones \
      --header "Authorization: Bearer $API_TOKEN" \
      --header "Content-Type: application/json" \
      --data '{
        "account": {"id": "'"$ACCOUNT_ID"'"},
        "name": "'"$domain"'",
        "type": "full"
      }')

    is_success=$(echo "$create_response" | jq -r '.success')
    DOMAIN_STATUS="pending"
    
    if [ "$is_success" != "true" ]; then
        error_msg=$(echo "$create_response" | jq -r '.errors[0].message // "Unknown error"')
        
        if [[ "$error_msg" == *"already exists"* ]]; then
            echo "  ℹ Domain already exists. Fetching existing Zone ID..." | tee -a "$LOG_FILE"
            get_response=$(curl --silent --request GET \
              --url "https://api.cloudflare.com/client/v4/zones?name=$domain" \
              --header "Authorization: Bearer $API_TOKEN" \
              --header "Content-Type: application/json")
            
            ZONE_ID=$(echo "$get_response" | jq -r '.result[0].id')
            DOMAIN_STATUS=$(echo "$get_response" | jq -r '.result[0].status')
            
            if [ -n "$ZONE_ID" ] && [ "$ZONE_ID" != "null" ]; then
                echo "    - Found Zone ID: $ZONE_ID (Status: $DOMAIN_STATUS)" | tee -a "$LOG_FILE"
                # Simpan ke file sementara
                echo "$domain:$ZONE_ID:$DOMAIN_STATUS" >> "$TMP_FILE"
            else
                echo "  ⚠ Failed to fetch Zone ID. Skipping..." | tee -a "$LOG_FILE"
            fi
        else
            echo "  ⚠ Failed to add domain: $error_msg" | tee -a "$LOG_FILE"
        fi
    else
        # Jika sukses ditambahkan baru
        ZONE_ID=$(echo "$create_response" | jq -r '.result.id')
        NS_1=$(echo "$create_response" | jq -r '.result.name_servers[0]')
        NS_2=$(echo "$create_response" | jq -r '.result.name_servers[1]')
        
        echo "  ✓ Domain successfully added!" | tee -a "$LOG_FILE"
        echo "    - Zone ID: $ZONE_ID" | tee -a "$LOG_FILE"
        echo "    - NS: $NS_1, $NS_2" | tee -a "$LOG_FILE"
        
        # Simpan ke file sementara
        echo "$domain:$ZONE_ID:pending" >> "$TMP_FILE"
    fi
    sleep 1
done < "$INPUT_FILE"

# =========================================================
# GLOBAL PAUSE FOR NS UPDATE
# =========================================================
echo -e "\n======================================================="
echo "⏸ PAUSED: BULK NS UPDATE REQUIRED"
echo "Please check the logs above and update the Nameservers"
echo "for all new domains at your respective registrars."
echo "Cloudflare requires domains to be ACTIVE for Email Routing."
echo "======================================================="

while true; do
    read -p "Have you updated ALL NS and are they active? (yes/exit): " user_confirm < /dev/tty
    user_confirm=$(echo "$user_confirm" | tr '[:upper:]' '[:lower:]')

    if [ "$user_confirm" = "yes" ]; then
        echo -e "\n→ Proceeding to Phase 2 (Email Routing setup)..." | tee -a "$LOG_FILE"
        break
    elif [ "$user_confirm" = "exit" ]; then
        echo "⏭ Exiting script. You can run this script again later to resume Phase 2." | tee -a "$LOG_FILE"
        rm -f "$TMP_FILE" # Hapus file sementara
        exit 0
    else
        echo "Invalid input. Please type 'yes' to continue or 'exit' to stop."
    fi
done

# =========================================================
# PHASE 2: ENABLE EMAIL ROUTING & WORKER
# =========================================================
echo -e "\n===================================" | tee -a "$LOG_FILE"
echo "PHASE 2: CONFIGURING EMAIL ROUTING" | tee -a "$LOG_FILE"
echo "===================================" | tee -a "$LOG_FILE"

# Baca data dari file sementara yang dibuat di Fase 1
while IFS=":" read -r domain zone_id status; do
    echo -e "\nConfiguring: $domain" | tee -a "$LOG_FILE"

    echo "  → Enabling Email Routing..." | tee -a "$LOG_FILE"
    enable_response=$(curl -s -X POST \
      "https://api.cloudflare.com/client/v4/zones/$zone_id/email/routing/enable" \
      -H "Authorization: Bearer $API_TOKEN" \
      -H "Content-Type: application/json" \
      -d "{}")
    
    if echo "$enable_response" | grep -q '"success":true'; then
        echo "  ✓ Email Routing enabled" | tee -a "$LOG_FILE"
    else
        echo "  ⚠ Failed to enable Email Routing. Ensure NS is fully resolved." | tee -a "$LOG_FILE"
    fi

    echo "  → Waiting 10 seconds for Cloudflare to prepare Email DNS..." | tee -a "$LOG_FILE"
    sleep 10

    echo "  → Setting catch-all to Worker ($WORKER_NAME)..." | tee -a "$LOG_FILE"
    rule_response=$(curl -s -X PUT \
      "https://api.cloudflare.com/client/v4/zones/$zone_id/email/routing/rules/catch_all" \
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
        error_detail=$(echo "$rule_response" | jq -r '.errors[0].message // "Unknown error"')
        echo "  ⚠ Failed to set Catch-all rule: $error_detail" | tee -a "$LOG_FILE"
    fi
    echo "-----------------------------------" | tee -a "$LOG_FILE"

done < "$TMP_FILE"

# Bersihkan file sementara
rm -f "$TMP_FILE"

echo -e "\n✅ Done! All domains have been fully configured." | tee -a "$LOG_FILE"
echo "Please open '$LOG_FILE' to view the complete summary." | tee -a "$LOG_FILE"