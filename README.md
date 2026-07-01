# cloudflare-email-worker-setup

Bulk automation script to add domains to Cloudflare, enable Email Routing, and route all incoming emails(ex: cloudmail) to a Cloudflare Worker.

## What it does

For each domain listed in `domains.txt`, the script will:

1. **Add the domain** to your Cloudflare account (or fetch the existing Zone ID if already added)
2. **Pause for nameserver update** — prompts you to update NS records at your registrar and confirm when active
3. **Enable Email Routing** on the zone
4. **Set up a catch-all rule** that forwards all emails to a Cloudflare Worker (`cloud-mail`)

All steps are logged to `cloudflare_setup_log.txt`.

## Prerequisites

- [jq](https://jqlang.github.io/jq/) installed
- A Cloudflare account with an API token that has permissions for zones and email routing
- Your domains' nameservers pointed to Cloudflare (the script will prompt you during setup)

## Setup

1. Clone this repo
2. Copy `.env.example` to `.env` and fill in your credentials:

```bash
cp .env.example .env
```

```
CLOUDFLARE_API_TOKEN="your-api-token-here"
CLOUDFLARE_ACCOUNT_ID="your-account-id-here"
```

3. Add your domains to `domains.txt` (one per line):

```
example.com
anotherdomain.com
```

4. Make the script executable:

```bash
chmod +x domaincloudflare.sh
```

## Usage

```bash
./domaincloudflare.sh
```

The script will process each domain sequentially. For new domains, it will pause and ask you to:

1. Update nameservers at your domain registrar
2. Type `yes` once the domain is active in Cloudflare, or `skip` to skip that domain

## Worker Name

The default worker name is `cloud-mail`. To change it, edit the `WORKER_NAME` variable in `domaincloudflare.sh`.

## Logs

Check `cloudflare_setup_log.txt` for a summary of all operations performed during each run.
