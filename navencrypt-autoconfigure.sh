#!/bin/bash
#
# Navencrypt automated-configuration script. This assumes Navencrypt is already installed.
#
# Author:: Ross McDonald (ross.mcdonald@cloudera.com)
# Copyright 2014, Cloudera
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

printf "Starting...\n"

######################################
# global configuration variables (change these to fit your environment)
######################################

# zTrustee Server to register against. This will default to [ztdemo.gazzang.net] if not set.
keyserver=""

# Registration credentials for authenticating with the keyserver
org=""
auth=""

# Storage and mount locations (can be either an array or string)
storage=( "/encrypted/.private" )
mount=( "/encrypted/mnt" )

# Data to encrypt/protect
to_encrypt=( "/etc/issue" )

# ACL categories to set
category=( "demo" )
acl_binary=( "/bin/cat" )

# Please note, the last 5 variables listed above correspond 1:1 with eachother.
# Every array must be of equal length. For example, if you would like to encrypt
# more than one target against the same mount, you must list the mount/storage
# location twice to match both targets.

######################################
# cosmetic, meta variables/functions
######################################

# This variable controls whether or not Navencrypt performs SSL hostname verification
# Setting to 'true' will make you more vulnerable to MITM attacks
insecure="false"

# Location to store randomly-generated master password
password_file="/root/navencrypt-password"

function err {
    printf "\n\x1b[31mError:\x1b[0m %s\n" "$*"
    exit 1
}

function printBanner {
    color="\x1b[34m"
    company_color="\x1b[32m"
    echo -e "$color                          

 ______                                                      
|  ___ \                                                _    
| |   | | ____ _   _ ____ ____   ____  ____ _   _ ____ | |_  
| |   | |/ _  | | | / _  )  _ \ / ___)/ ___) | | |  _ \|  _) 
| |   | ( ( | |\ V ( (/ /| | | ( (___| |   | |_| | | | | |__ 
|_|   |_|\_||_| \_/ \____)_| |_|\____)_|    \__  | ||_/ \___)
                                           (____/|_|         
                                                    Powered by$company_color Cloudera\x1b[0m"
    echo ""
}

function createRandomPassword {
    test -f "$password_file" && return
    printf "Creating a password file at '%s'\n" "$password_file"
    (
        umask 077
        tr -dc 'A-Za-z0-9_' < /dev/urandom | head -c 30 > "$password_file"
    )
    if [[ ! -f "$password_file" ]]; then
        err "Password file ($password_file) could not be created. Please make sure that directory exists."
    fi
    chown root:root "$password_file"
    chmod 400 "$password_file"
}

function verifyConnectivity {
    local target_host="$1"
    command -v curl &>/dev/null || err "curl needs to be installed in order to determine connectivity."
    printf "Checking connectivity to the '%s' keystore..." "$target_host"
    curl -sSf "http://${target_host}" &>/dev/null || err "Couldn't connect to keyserver over port 80. Check connectivity to '${target_host}'."

    local curl_args=(-sSf)
    if [[ "$insecure" = "true" ]]; then
        curl_args+=(-k)
    fi
    curl "${curl_args[@]}" "https://${target_host}/?a=fingerprint" &>/dev/null || err "Couldn't connect to keyserver over port 443. Check connectivity to '${target_host}'."
    printf " connection verified.\n"
}

function registerClient {
    test -f /etc/navencrypt/keytrustee/clientname && printf "Client is already registered. Skipping registration.\n" && return
    test -z "$keyserver" && err "No key server specified for registration."
    test -z "$org" && err "No organization specified for registration with [$keyserver] server."
    test -z "$auth" && err "No authorization code specified for registration against the [$org] organization."
    verifyConnectivity "$keyserver"

    local register_args=(register -s "$keyserver" -t single-passphrase)
    if [[ -n "$org" ]]; then
        register_args+=(-o "$org")
    fi
    if [[ -n "$auth" ]]; then
        register_args+=(--auth="$auth")
    fi
    if [[ "$insecure" = "true" ]]; then
        register_args+=(--skip-ssl-check)
    fi

    printf "Registering client with keyserver [%s]...\n" "$keyserver"
    local password
    password="$(<"$password_file")"
    if ! printf "%s\n%s\n" "$password" "$password" | navencrypt "${register_args[@]}" | tail -n+3; then
        err "Could not register with keyserver [$keyserver]. Please check command output for more information."
    fi
}

function prepareClient {
    test "${#storage[@]}" -eq "${#mount[@]}" || err "Unequal number of storage/mount locations."
    test "${#storage[@]}" -eq 0 && printf "No mount/storage locations specified. Skipping prepare step.\n" && return

    local count=0
    while [[ $count -lt ${#storage[@]} ]]; do
        if ! grep -qF "${storage[$count]}" /etc/navencrypt/ztab 2>/dev/null && ! grep -qF "${mount[$count]}" /etc/navencrypt/ztab 2>/dev/null; then
            printf "Mounting encrypted partition at [%s], storage at [%s]\n" "${storage[$count]}" "${mount[$count]}"
            if [[ -L "${storage[$count]}" ]]; then
                storage[count]="$(readlink -f -- "${storage[$count]}")"
                printf "\t- You specified a symbolic link. Setting new storage target to [%s].\n" "${storage[$count]}"
            fi

            if [[ -b "${storage[$count]}" ]]; then
                printf "\t- Block device specified. Cleaning device.\n"
                dd if=/dev/zero of="${storage[$count]}" bs=1M count=1 &>/dev/null
            else
                if [[ ! -d "${storage[$count]}" ]]; then
                    mkdir -p -- "${storage[$count]}" && printf "\t- Storage directory [%s] created.\n" "${storage[$count]}"
                fi
            fi
            if [[ ! -d "${mount[$count]}" ]]; then
                mkdir -p -- "${mount[$count]}" && printf "\t- Directory [%s] created.\n" "${mount[$count]}"
            fi

            if ! navencrypt-prepare "${storage[$count]}" "${mount[$count]}" < "$password_file"; then
                err "Could not prepare directory. Please check command output for more information."
            fi
            printf "\n"
        fi
        ((count++))
    done
}

function encryptData {
    test "${#to_encrypt[@]}" -eq 0 && printf "No targets specified for encryption. Skipping encryption step.\n" && return
    test "${#to_encrypt[@]}" -eq "${#mount[@]}" || err "Unequal number of mount locations and encryption targets. These values need to correspond 1:1."
    test "${#to_encrypt[@]}" -eq "${#category[@]}" || err "Unequal number of encryption targets and ACL categories. These values need to correspond 1:1."

    local count=0
    while [[ $count -lt ${#to_encrypt[@]} ]]; do
        if [[ -L "${to_encrypt[$count]}" ]]; then
            printf "Skipping encryption of [%s], as it's already a symbolic link.\n" "${to_encrypt[$count]}"
        else
            if [[ ! -d "${to_encrypt[$count]}" ]]; then
                mkdir -p -- "${to_encrypt[$count]}" && printf "Target [%s] does not exist, creating directory.\n" "${to_encrypt[$count]}"
            fi
            printf "Encrypting target [%s]\n" "${to_encrypt[$count]}"
            if ! navencrypt-move encrypt "@${category[$count]}" "${to_encrypt[$count]}" "${mount[$count]}" < "$password_file"; then
                err "Could not encrypt object '${to_encrypt[$count]}'. Please check command output for more information."
            fi
        fi
        ((count++))
    done
}

function addRules {
    test "${#acl_binary[@]}" -eq "${#category[@]}" || err "Unequal number of ACL processes and ACL categories. These values need to correspond 1:1."

    local count=0
    while [[ $count -lt ${#acl_binary[@]} ]]; do
        if ! navencrypt acl --list < "$password_file" | grep -qE "${category[$count]}.*${acl_binary[$count]}"; then
            printf "Creating ACL rule for target [%s], under the [@%s] category\n" "${acl_binary[$count]}" "${category[$count]}"
            if ! navencrypt acl --add -r "ALLOW @${category[$count]} * ${acl_binary[$count]}" < "$password_file" | tail -n+2; then
                err "Could not add ACL for binary '${acl_binary[$count]}'. Please check command output for more information."
            fi
        fi
        ((count++))
    done
}

function main {
    printBanner
    test "$UID" -eq 0 || err "Please run with administrative privileges."
    command -v navencrypt &>/dev/null || err "Please install Navencrypt before continuing."
    printf "\n"
    createRandomPassword
    registerClient
    prepareClient
    encryptData
    addRules
    printf "\nCompleted! Your Navencrypt password can be found at: %s\n" "$password_file"
}

main
