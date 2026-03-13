# Scripts Repository

This repository is a collection of small, practical scripts created to automate recurring tasks.

The main purpose of the repo is to keep useful command-line utilities in one place, versioned, documented, and easy to reuse. Instead of leaving working solutions scattered across shell history, notes, or old folders, this repository turns them into maintainable scripts with a clear purpose.

Right now, the first script in the repository is focused on local HTTPS domain setup for Apache-based development environments.

## Repository Goal

This repository exists to:

- store reusable scripts
- document what each script does
- make repetitive workflows easier to reproduce
- keep personal automation tools organized in a Git repository

Over time, more scripts can be added for development, server setup, maintenance, and day-to-day automation.

## Current Script

### `createlocaldomain.sh`

`createlocaldomain.sh` automates the creation of a local HTTPS development domain and connects it to a backend service through Apache or httpd.

It is intended for setups where a web server works as a reverse proxy in front of an application running on a local port, such as a Node.js or Express service on `localhost:3000`.

## What the Script Does

The script prompts for:

- a domain or subdomain
- a backend port
- a `ServerAdmin` email
- the target web server: `apache2` or `httpd`

Then it performs the following actions:

1. Validates the required dependencies.
2. Detects the machine LAN IP for reference.
3. Installs the local `mkcert` CA if needed.
4. Generates a trusted certificate for the requested domain.
5. Replaces previously generated config and certificate files for the same domain.
6. Creates an HTTP virtual host that redirects traffic to HTTPS.
7. Creates an HTTPS virtual host that proxies requests to the selected backend port.
8. Adds reverse-proxy headers such as `X-Forwarded-Proto`, `X-Forwarded-Port`, and `X-Forwarded-Host`.
9. Updates `/etc/hosts` so the domain resolves locally to `127.0.0.1`.
10. Enables the required Apache modules and site configuration when `apache2` is selected.
11. Validates the web server configuration and reloads the service.

## Why This Script Exists

Setting up a local HTTPS domain manually usually means repeating the same steps every time:

- generate a certificate
- move certificate files into the correct location
- create virtual host files
- configure HTTP to HTTPS redirection
- enable reverse proxy modules
- edit `/etc/hosts`
- reload Apache safely

This script turns that process into one repeatable workflow.

It also handles an important Linux and `mkcert` edge case: certificates must be generated with the correct user context so the browser trusts the local CA instead of accidentally creating a second CA under `root`.

## Typical Use Case

This script is useful when you want to expose local services through friendly HTTPS domains such as:

- `registry.example.local`
- `api.example.local`
- `docs.example.local`

A common scenario is:

- Apache listens on ports `80` and `443`
- the generated vhost forwards traffic to a local backend
- the browser opens the service through a trusted local certificate

## Requirements

- Linux
- `bash`
- `mkcert`
- `sudo`
- `awk`
- `sed`
- `grep`
- `hostname`
- `ip`
- either `apache2` or `httpd`

For Firefox and other NSS-based browsers, `libnss3-tools` is usually required so `mkcert` can install the local CA into the browser trust store.

## Usage

```bash
chmod +x createlocaldomain.sh
./createlocaldomain.sh
```

The script uses `sudo` internally when system-level changes are required.

## Important Note

Run the script as your normal user, not directly as `root`.

The script is designed to preserve the correct `mkcert` user context so that generated certificates are tied to the browser-trusted local CA.
