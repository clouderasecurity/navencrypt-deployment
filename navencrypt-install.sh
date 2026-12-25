#!/bin/bash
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
#
# Currently* supported Linux distributions for Navencrypt:
#   - Ubuntu 12.04
#   - Amazon Linux 2013.09
#   - RHEL/CentOS 5.9+ (untested), 6.x
#
# * Please check Navencrypt product page for full listing of supported distros.

printf "Starting...\n"

#####
# Global variables
#####

log_file="$(mktemp /tmp/navencrypt-install.XXXXXX.log)"

declare package_manager
declare architecture
declare operating_system
declare codename
declare version

#####
# Error handling
#####

function err {
    printf "\n\nFATAL -- %s\n\n" "$*"
    test -f "$log_file" && cat "$log_file"
    exit 1
}

#####
# Installation helper functions
#####

# Determine which package manager the system is using. Only `apt-get` and `yum` are currently supported.
function get_package_manager {
    if [[ -x /usr/bin/yum ]]; then
        package_manager="yum"
    elif [[ -x /usr/bin/apt-get ]]; then
        package_manager="apt-get"
    else
        err "Could not find any valid package managers. Stopping."
    fi
    return 0
}

# Retrieve system architecture.
function get_architecture {
    architecture="$(uname -p)"
    return 0
}

# Determine the system Linux distribution.
function get_distribution {
    if [[ -f /etc/lsb-release ]] && grep -qi "ubuntu" /etc/lsb-release; then
        operating_system="ubuntu"
    elif [[ -f /etc/redhat-release ]]; then
        if [[ -f /etc/oracle-release ]]; then
            operating_system="oracle"
        elif [[ -f /etc/centos-release ]]; then
            operating_system="centos"
        else
            operating_system="redhat"
        fi
    elif [[ -f /etc/system-release ]]; then
        operating_system="amazon"
    else
        err "Could not reliably determine operating system. Stopping."
    fi
    return 0
}

# Retrieve detailed version information for the system.
function get_version_information {
    case "$operating_system" in
        ubuntu )
        codename="$(tr '=' ' ' < /etc/lsb-release | awk '/CODENAME/ { print $2 }')"
        test -z "$codename" && err "Could not determine $operating_system codename/version. Stopping."
        version="$(tr '=' ' ' < /etc/lsb-release | awk '/DISTRIB_RELEASE/ { print $2 }')"
        test -z "$version" && printf "Could not determine version information. Continuing, but this might cause issues later.\n"
        ;;
        redhat | oracle | centos )
        version="$(grep -i '\<[0-9]\.[0-9]' "/etc/${operating_system}-release" | tr -d '[:alpha:],[=(=],[=)=],[:blank:]')"
        test -z "$version" && err "Could not determine $operating_system version. Stopping."
        ;;
        amazon )
        # set to 6 due to there not being a repo for amazon linux
        version="6"
        ;;
        * )
        err "Invalid operating system version (get_version_information). Stopping."
        ;;
    esac
    return 0
}

# Determine all system settings and parameters (version, codenames, etc.).
function set_system_parameters {
    get_package_manager || err "Could not determine your package manager information."
    get_architecture || err "Could not reliably determine your architecture."
    get_distribution || err "Could not reliably determine your Linux distribution."
    get_version_information || err "Could not reliably determine your distribution version information."
    printf "System parameters:\n"
    printf "\t- operating system = %s\n" "$(uname -s)"
    printf "\t- distribution = %s\n" "$operating_system"
    if [[ "$operating_system" = "ubuntu" ]]; then
        printf "\t- codename = %s\n" "$codename"
    fi
    printf "\t- version = %s\n" "$version"
    printf "\t- architecture = %s\n" "$architecture"
    printf "\t- kernel version = %s\n" "$(uname -r)"
    printf "\t- package manager = %s\n" "$package_manager"
    printf "\n* If errors are encountered, please send the above information to support@gazzang.com.\n\n"
    return 0
}

# Ensure Gazzang repositories are installed and active.
function check_repositories {
    local build_version="stable"
    case "$package_manager" in
        "yum" )
        if [[ ! -f /etc/yum.repos.d/gazzang.repo ]]; then
            printf "Creating Gazzang repo file.\n"
            printf "[gazzang]\nname=RHEL %s - Gazzang\nbaseurl=https://archive.gazzang.com/redhat/%s/%s\nenabled=1\ngpgcheck=1\ngpgkey=https://archive.gazzang.com/gpg_gazzang.asc\n" "$build_version" "$build_version" "${version:0:1}" > /etc/yum.repos.d/gazzang.repo
            curl -sSfO https://archive.gazzang.com/gpg_gazzang.asc && rpm --import gpg_gazzang.asc && rm -f -- gpg_gazzang.asc && printf "Gazzang GPG signing key imported.\n"
        fi
        local vault_repo_url="http://vault.centos.org/${version}/os/${architecture}"
        if ! grep -rqF "$vault_repo_url" /etc/yum.repos.d/ &>"$log_file" && [[ "$operating_system" = "centos" ]] && [[ "$version" != "6.5" ]]; then
            printf "Adding temporary repo for previous releases of CentOS.\n"
            printf "\n[C6.4-base]\nname=CentOS-6.4 - Base\nbaseurl=%s\ngpgcheck=1\ngpgkey=file:///etc/pki/rpm-gpg/RPM-GPG-KEY-CentOS-6\nenabled=1\n" "$vault_repo_url" >> /etc/yum.repos.d/gazzang.repo
        fi
        if grep -q "enabled=0" /etc/yum.repos.d/gazzang.repo &>"$log_file"; then
            printf "Re-enabling Gazzang repositories.\n"
            sed -i 's/enabled=0/enabled=1/' /etc/yum.repos.d/gazzang.repo &>"$log_file"
        fi
        if ! compgen -G "/etc/yum.repos.d/*epel*" > /dev/null; then
            printf "Adding the EPEL repository.\n"
            if [[ "${version:0:1}" -eq 6 ]]; then
                rpm -Uvh https://download.fedoraproject.org/pub/epel/6/i386/epel-release-6-8.noarch.rpm &>"$log_file" || printf "Could not add EPEL repository. This might cause package resolution errors later.\n"
            elif [[ "${version:0:1}" -eq 5 ]]; then
                rpm -Uvh https://download.fedoraproject.org/pub/epel/5/i386/epel-release-5-4.noarch.rpm &>"$log_file" || printf "Could not add EPEL repository. This might cause package resolution errors later.\n"
            else
                printf "Skipped adding EPEL repository.\n"
            fi
        fi
        ;;
        "apt-get" )
        if ! grep -q "gazzang" /etc/apt/sources.list &>"$log_file"; then
            printf "Adding Gazzang repository to apt-get's sources list.\n"
            printf "deb https://archive.gazzang.com/ubuntu/%s %s main\n" "$build_version" "$codename" >> /etc/apt/sources.list
            if curl -sSfL https://archive.gazzang.com/gpg_gazzang.asc | apt-key add - &>"$log_file"; then
                printf "Gazzang GPG signing key imported.\n"
            else
                printf "Could not import Gazzang's GPG signing key. This might cause issues during the install.\n"
            fi
        fi
        ;;
        * )
        err "Invalid package manager (check_repositories)."
        ;;
    esac
    return 0
}

# Install Navencrypt prerequisites for the system.
function install_prerequisites {
    local required_packages=( "make" "perl" "lsof" "haveged" )
    local check_cmd=()
    local refresh_cmd=()
    if [[ "$package_manager" = "yum" ]]; then
        check_cmd=(rpm -q)
        refresh_cmd=(yum clean all)
        required_packages+=( "kernel-devel-$(uname -r)" "kernel-headers-$(uname -r)" )
    elif [[ "$package_manager" = "apt-get" ]]; then
        check_cmd=(dpkg -l)
        refresh_cmd=(apt-get update)
        required_packages+=( "linux-headers-$(uname -r)" )
    else
        err "Invalid package manager configuration (check_prerequisites)."
    fi
    printf "Refreshing package manager listings.\n" && "${refresh_cmd[@]}" &>"$log_file"
    for package in "${required_packages[@]}"; do
        printf "Checking for package %s.\n" "$package"
        if ! "${check_cmd[@]}" "$package" &>"$log_file"; then
            printf "\t- Package %s not installed. Attempting to install with %s.\n" "$package" "$package_manager"
            "$package_manager" install "$package" -y &>"$log_file"
            if ! "${check_cmd[@]}" "$package" &>"$log_file"; then
                printf "\t- Could not install %s. Continuing, but this might cause issues later.\n" "$package"
            else
                printf "\t- Successfully installed.\n"
            fi
        else
            printf "\t- Already installed.\n"
        fi
    done
}

# Install Navencrypt.
function install_navencrypt {
    printf "Checking for navencrypt.\n"
    case "$operating_system" in
        "centos" | "redhat" | "oracle" )
        rpm -q navencrypt &>"$log_file" && printf "\t- Already installed.\n" && return 0
        printf "\t- Not present. Installing Navencrypt with yum.\n"; yum install navencrypt -y &>"$log_file" || err "Navencrypt could not be installed. Stopping."
        chkconfig --level 2345 navencrypt-mount on &>"$log_file"
        chkconfig --level 2345 haveged on &>"$log_file"
        ;;
        "ubuntu" | "debian" )
        dpkg --list | grep -q navencrypt &>"$log_file" && printf "\t- Already installed.\n" && return 0
        printf "\t- Not present. Installing Navencrypt with apt-get.\n" && apt-get install navencrypt -y &>"$log_file"
        ;;
        "amazon" )
        rpm -q navencrypt &>"$log_file" && printf "\t- Already installed.\n" && return 0
        # Begin hack
        printf "\t- Switching to Amazon Linux configuration.\n"
        printf "\t- Removing cryptsetup* packages.\n" && yum remove 'cryptsetup*' -y &>"$log_file"
        printf "\t- Readding keyutils.\n" && yum install keyutils -y &>"$log_file"
        printf "\t- Re-installing cryptsetup-luks-libs-1.2.0-7.\n" && wget https://s3.amazonaws.com/gazzang-implementation/cryptsetup-luks-libs-1.2.0-7.el6.x86_64.rpm &>"$log_file" && rpm -i cryptsetup-luks-libs-1.2.0-7.el6.x86_64.rpm &>"$log_file"
        printf "\t- Re-installing ecryptfs-utils-82-6.el6_1.3.\n" && wget https://s3.amazonaws.com/gazzang-implementation/ecryptfs-utils-82-6.el6_1.3.x86_64.rpm &>"$log_file" && rpm -i ecryptfs-utils-82-6.el6_1.3.x86_64.rpm &>"$log_file"
        printf "\t- Re-installing trousers-0.3.4-4.\n" && wget https://s3.amazonaws.com/gazzang-implementation/trousers-0.3.4-4.el6.x86_64.rpm &>"$log_file" && rpm -i trousers-0.3.4-4.el6.x86_64.rpm &>"$log_file"
        rm -f -- ./*.rpm &>"$log_file"
        # End hack
        printf "\t- Installing Navencrypt with yum.\n"; yum install navencrypt -y &>"$log_file" || err "Navencrypt could not be installed. Stopping."
        chkconfig --level 2345 navencrypt-mount on &>"$log_file"
        chkconfig --level 2345 haveged on &>"$log_file"
        ;;
        * )
        err "Invalid package manager (install_navencrypt)."
        ;;
    esac
    command -v navencrypt &>"$log_file" || err "Navencrypt could not be installed (install_navencrypt)."
    return 0
}

# Disable repositories to prevent unintended upgrades.
function disable_repositories {
    case "$operating_system" in
        "redhat" | "centos" | "oracle" | "amazon" )
        if ! sed -i 's/enabled=1/enabled=0/' /etc/yum.repos.d/gazzang.repo &>"$log_file"; then
            printf "Could not disable Gazzang repositories. Please disable to prevent accidental upgrades.\n" && return 1
        else
            printf "Gazzang %s repositories disabled to prevent accidental upgrade.\n" "$package_manager" && return 0
        fi
        ;;
        "ubuntu" )
        if ! sed -i '/gazzang/d' /etc/apt/sources.list &>"$log_file"; then
            printf "Could not disable Gazzang repository. Please disable to prevent accidental upgrades.\n" && return 1
        else
            printf "Gazzang repository removed from %s sources list.\n" "$package_manager" && return 0
        fi
        ;;
        * )
        err "Invalid operating system (disable_repositories)."
        ;;
    esac
    return 0
}

# Remove navencrypt-ping cron job.
function remove_navencrypt_ping {
    if [[ -f /etc/cron.hourly/navencrypt-ping ]]; then
        rm -f -- /etc/cron.hourly/navencrypt-ping &>"$log_file"
    fi
}

# Check status of kernel module. If not present, build it.
function check_zncryptfs {
    command -v navencrypt-module-setup &>"$log_file" || err "Navencrypt not installed (check_zncryptfs). Stopping."
    printf "Checking for Navencrypt kernel module.\n"
    if ! compgen -G "/var/lib/dkms/zncryptfs/3*/$(uname -r)*/$(uname -i)/module/*.ko" > /dev/null; then
        printf "\t- Not found. Building Navencrypt kernel module.\n"
        if ! navencrypt-module-setup; then
            err "Navencrypt kernel module (zncryptfs) did not build correctly."
        fi
    else
        printf "\t- Already present.\n"
    fi
    return 0
}

# Start the haveged service. This aids in secure key generation during Navencrypt's registration phase.
function start_haveged {
    if ! /etc/init.d/haveged start &>"$log_file"; then
        printf "Could not start the haveged process. This might dramatically slow down your registration process. Continuing.\n"
        return 1
    fi
    printf "Haveged (used for secure key generation) started.\n"
    return 0
}

# Stop apparmor (if applicable). If you have a requirement on apparmor, please contact support@gazzang.com.
function stop_apparmor {
    command -v apparmor_status &>"$log_file" || return
    printf "Checking current apparmor status.\n"
    if ! apparmor_status | grep -q "0 profiles are in enforce mode." &>"$log_file"; then
        service apparmor stop &>"$log_file" && printf "\t- Service stopped.\n"
        service apparmor teardown &>"$log_file" && printf "\t- Process tear-down complete.\n"
        update-rc.d apparmor disable &>"$log_file" && printf "\t- Removed from start-order.\n"
        printf "\n*If you would like to re-enable apparmor, please contact support@gazzang.com\n\n"
    else
        printf "\t- Not running.\n"
    fi
}

# Stop selinux (if applicable). If you have a requirement on selinux, please contact support@gazzang.com.
function stop_selinux {
    command -v sestatus &>"$log_file" || return
    printf "Checking current selinux status.\n"
    if sestatus | grep -q "Current mode:.*enforcing" &>"$log_file"; then
        setenforce 0 &>"$log_file" && printf "\t- Currently enabled. Disabling.\n"
    else
        printf "\t- Already disabled.\n"
    fi

    if [[ -f /etc/selinux/config ]] && grep -q "SELINUX=enforcing" /etc/selinux/config &>"$log_file"; then
        sed -i.before_navencrypt 's/SELINUX=enforcing/SELINUX=disabled/' /etc/selinux/config && printf "\t- Modified configuration from enforcing to disabled.\n"
    fi
}

#####
# Script meta
#####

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

function check_for_root {
    test "$UID" -eq 0 || err "Please rerun with super user (sudo/root) privileges."
    return 0
}

function check_script_prerequisites {
    check_for_root
    command -v curl &>"$log_file" || err "The program 'curl' is required for this script to run. Please install before continuing."
    return 0
}


#####
# Main function
#####

function main {
    start_time="$(date +%s)"
    printBanner
    check_script_prerequisites
    set_system_parameters
    check_repositories
    install_prerequisites || err "System prerequisites could not be installed. Please check log output for more detail."
    install_navencrypt || err "Could not install Navencrypt. Please check logs for more detail."
    remove_navencrypt_ping
    check_zncryptfs
    start_haveged
    stop_apparmor
    stop_selinux
    disable_repositories
    end_time="$(date +%s)"
}

main "$@"

#####
# Fin
#####

printf "\nExecution completed (took %d second(s)).\n" "$(( end_time - start_time ))"
