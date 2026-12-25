#!/bin/bash
#
# Navencrypt interactive configuration script. This assumes Navencrypt is already installed.
#
# Author:: Ross McDonald (<ross.mcdonald@gazzang.com>)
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
    printf -- "- Creating a password file at '%s'. You'll want to change this once configuration is completed.\n" "$password_file"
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
    printf -- "- Checking connectivity to the '%s' keystore.... " "$target_host"
    curl -sSf "https://${target_host}/?a=fingerprint" &>/dev/null || err "Couldn't connect to keyserver. Check connectivity to '${target_host}'."
    printf "connection valid.\n"
}

function displayNavencryptPartitions {
    printf "\n==================================================\n"
    printf "\nYou currently have the following mount points available:\n\n"
    awk '/^\// { print $1 }' /etc/navencrypt/ztab
    printf "\n==================================================\n"
}

function registerClient {
    test -f /etc/navencrypt/keytrustee/clientname && printf "\n- Navencrypt is already registered. Skipping registration process.\n\n" && return
    printf "\n- What zTrustee Server would you like to register against? [ztdemo.gazzang.net]\n"
    read -r keyserver < /dev/tty
    test -z "$keyserver" && keyserver="ztdemo.gazzang.net"
    verifyConnectivity "$keyserver"

    if [[ -z "$org" ]]; then
        printf -- "- What organization would you like to register against? []\n"
        read -r org < /dev/tty
    fi
    if [[ -z "$auth" ]]; then
        printf -- "- What is the authorization code for the '%s' organization? []\n" "$org"
        read -r auth < /dev/tty
    fi

    local register_args=(register -s "$keyserver" -t single-passphrase)
    # Test for 0 length strings to maintain compatibility with classic reg mode
    if [[ -n "$org" ]]; then
        register_args+=(-o "$org")
    fi
    if [[ -n "$auth" ]]; then
        register_args+=(--auth="$auth")
    fi

    printf "\n==================================================\n"
    printf "\nNote! This is the command we will be using to register Navencrypt:\n"
    printf "\n\$ navencrypt %s\n" "${register_args[*]}"
    printf "\nPlease feel free to save this for future use.\n"
    printf "==================================================\n\n"

    printf -- "- Registering...\n"
    local password
    password="$(<"$password_file")"
    if ! printf "%s\n%s\n" "$password" "$password" | navencrypt "${register_args[@]}"; then
        err "Could not register with keyserver. Please check command output for more information."
    fi
    printf "\n"
}

function prepareClient {
    echo -e '\n- Do you need to prepare any drives/directories for encryption? [no]'
    read -r response < /dev/tty
    [[ "${response:0:1}" = "y" || "${response:0:1}" = "Y" ]] || return
    unset response

    echo '- Where would you like to store the encrypted data? [/var/lib/navencrypt/.private]'
    read -r storage < /dev/tty
    test -z "$storage" && storage="/var/lib/navencrypt/.private"
    grep -qF "$storage" /etc/navencrypt/ztab 2>/dev/null && err "The location '$storage' is already marked as an encrypted partition. Remove it before continuing."
    if [[ -L "$storage" ]]; then
        storage="$(readlink -f -- "$storage")"
        echo "- You specified a symbolic link. Setting new storage target to '$storage'."
    fi
    test -b "$storage" && err "Sorry, block-level encryption is not supported by this script (yet)."
    if [[ ! -d "$storage" ]]; then
        mkdir -p -- "$storage" && echo "- Storage target created."
    fi

    echo '- Where would you like to mount the encrypted partition? [/var/lib/navencrypt/encrypted]'
    read -r mount < /dev/tty
    test -z "$mount" && mount="/var/lib/navencrypt/encrypted"
    grep -qF "$mount" /etc/navencrypt/ztab 2>/dev/null && err "The location '$mount' is already marked as an encrypted partition. Remove it before continuing."
    if [[ ! -d "$mount" ]]; then
        mkdir -p -- "$mount" && echo "- Mount target created."
    fi

    printf "\n==================================================\n"
    printf "\nNote! This is the command we will be using to prepare the partition:\n"
    printf "\n\$ navencrypt-prepare %s %s\n" "$storage" "$mount"
    printf "\n==================================================\n"

    echo "- Creating encrypted partition..."
    if ! navencrypt-prepare "$storage" "$mount" < "$password_file"; then
        err "Could not prepare directory. Please check command output for more information."
    fi
    echo ""
}

function encryptData {
    printf "\n- Do you want to encrypt any data? [no]\n"
    read -r response < /dev/tty
    [[ "${response:0:1}" = "y" || "${response:0:1}" = "Y" ]] || return
    unset response

    printf -- "- What directory would you like to encrypt?\n"
    read -r to_encrypt < /dev/tty
    test -z "$to_encrypt" && err "A valid directory or file location must be specified."
    if [[ -L "$to_encrypt" ]]; then
        to_encrypt="$(readlink -f -- "$to_encrypt")"
        printf -- "- You specified a symbolic link. Setting new encryption target to '%s'.\n" "$to_encrypt"
    fi
    [[ -d "$to_encrypt" || -f "$to_encrypt" ]] || err "A valid directory or file location must be specified."

    if [[ -z "$mount" ]]; then
        displayNavencryptPartitions
        printf -- "- What mount location would you like to use to store this data in? []\n"
        read -r mount < /dev/tty
        test -z "$mount" && err "A valid encrypted partition must be specified."
    else
        printf -- "- You specified the mount location '%s' from before. Would you like to use that location to store this encrypted data? [yes]\n" "$mount"
        read -r response < /dev/tty
        test -z "$response" && response="yes"
        if [[ "${response:0:1}" = "n" || "${response:0:1}" = "N" ]]; then
            displayNavencryptPartitions
            printf -- "- What mount location would you like to use to store this data in? []\n"
            read -r mount < /dev/tty
            grep -qF "$mount" /etc/navencrypt/ztab 2>/dev/null || err "A valid encrypted partition must be specified."
        fi
        unset response
    fi
    test -z "$mount" && err "You need to specify a valid mount location."

    printf -- "- What category name would you like to encrypt this data with? [encrypted]\n"
    read -r category < /dev/tty
    test -z "$category" && category="encrypted"

    printf "\n==================================================\n"
    printf "\nNote! This is the command we will be using to encrypt:\n"
    printf "\n\$ navencrypt-move encrypt @%s %s %s\n" "$category" "$to_encrypt" "$mount"
    printf "\n==================================================\n"

    printf -- "- Encrypting target data...\n"
    if ! navencrypt-move encrypt "@${category}" "$to_encrypt" "$mount" < "$password_file"; then
        err "Could not encrypt object '$to_encrypt'. Please check command output for more information."
    fi
    printf "\n"
}

function addRules {
    printf "\n- Do you want to set any ACL rules? [no]\n"
    read -r response < /dev/tty
    [[ "${response:0:1}" = "y" || "${response:0:1}" = "Y" ]] || return
    unset response

    printf -- "- What binary would you like to allow access to the encrypted data?\n"
    read -r binary < /dev/tty
    test -z "$binary" && err "Please specify a valid binary."

    if [[ -L "$binary" ]]; then
        binary="$(readlink -f -- "$binary")"
        printf -- "- You specified a symbolic link. Setting new binary target to '%s'.\n" "$binary"
    fi
    test -x "$binary" || err "A valid executable must be specified."

    if [[ -z "$category" ]]; then
        printf -- "- What category name would you like to set for this rule? [encrypted]\n"
        read -r category < /dev/tty
        test -z "$category" && category="encrypted"
    else
        printf -- "- You used the category name '%s' before. Would you like to use the same name? [yes]\n" "$category"
        read -r response < /dev/tty
        test -z "$response" && response="yes"
        if [[ "${response:0:1}" = "n" || "${response:0:1}" = "N" ]]; then
            printf -- "- What category name would you like to set for this rule? [encrypted]\n"
            read -r category < /dev/tty
            test -z "$category" && category="encrypted"
        fi
    fi
    test -z "$category" && err "A valid category name needs to be specified."

    printf "\n==================================================\n"
    printf "\nNote! This is the command we will be using to add the ACL:\n"
    printf "\n\$ navencrypt acl --add -r \"ALLOW @%s * %s\"\n" "$category" "$binary"
    printf "\n==================================================\n"

    printf "Creating ACL rule...\n"
    if ! navencrypt acl --add -r "ALLOW @${category} * ${binary}" < "$password_file"; then
        err "Could not add ACL for binary '$binary'. Please check command output for more information."
    fi
    printf "\n"
}

function printConclusion {
    printf "\nCompleted!\n"
    printf "We have randomly generated a password for you at '%s'. \nThis can (and should) be changed by running the following command:\n" "$password_file"
    printf "\n\t\$ navencrypt key --change\n"
    printf "\nWhich will prompt you for your own master password.\n"
}

function main {
    printBanner
    test "$UID" -eq 0 || err "Please run with administrative privileges."
    command -v navencrypt &>/dev/null || err "Please install Navencrypt before continuing."
    createRandomPassword
    registerClient
    prepareClient
    encryptData
    addRules
    printConclusion
}

main

exit 0
