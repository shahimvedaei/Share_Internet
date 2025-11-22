#!/bin/bash
#
# eLinux <-> PC Internet Sharing Setup Script
# ---------------------------------------------------------
# Authors: Hossein Lachini, Shahim Vedaei (shahim.vedaei@gmail.com)
# GitHub: https://github.com/HosseinLachini
# LinkedIn: https://www.linkedin.com/in/hossein-lachini/
# License: GPL-2.0
#
# Description:
#   Share internet from a Linux PC to an embedded Linux board
#   (via Ethernet, USB-RNDIS, or LAN) for development, SSH, or NFS root setups.
#   Works automatically with both root and non-root users.
# ---------------------------------------------------------

# User defines
DEBUG=true
# Script Version
SW_VERSION="2.0"

# Internal defines
# Logging levels
LOG_ERROR=3
LOG_WARN=2
LOG_INFO=1
LOG_DEBUG=0
# Input types
TYPE_QA=0
TYPE_YN=1
TYPE_SEL=2
# Colors
 CLRED=$'\e[31m'
 CLYELLOW=$'\e[33m'
 CLGREEN=$'\e[32m'
 CLNC=$'\e[0m'
# Roles
ROLE_SERVER="SERVER"
ROLE_CLIENT="CLIENT"

set -e
# Redirect all output to stderr except the return value
# Duplicttes file descriptor 1 (stdout) to file descriptor 3.
# This means that anything write to >&3 will go to the original stdout.
exec 3>&1

# Welcome banner
echo "
                ......0000....
         ...........000000000000000.
       ..........000000000000000000000.
    .............0000.000000000000000000..
  ........................0000000000000000.
 .............000000000000000000.00000000000.
............0000000000000000..00000...000000.
............000000000000000000................
.0..................000000000000..............
.0000................000000000................
..0000................00000000...............
 .000.................000000................
  .0..................00000................
    .....................................
       ...............................
           ........................
                 ............

Internet Sharing
Share your PC's internet with eLinux boards
Copyright (C) 2025 Hossein Lachini and Shahim Vedaei
Version: ${SW_VERSION}
------------------------------------------------"

# Function: Logging utility
# $1: level (LOG_ERROR, LOG_INFO, LOG_DEBUG)
# $2: message
# $3: color (OPTIONAL) - Only for INFO level
logging() {
    local level="$1"
    local message="$2"
    local color="$3"


    # ERROR
    if [[ "$level" -eq "$LOG_ERROR" ]]; then
        header="${CLRED}ERROR:"
        message="${header} ${message}${CLNC}"
    # WARNING
    elif [[ "$level" -eq "$LOG_WARN" ]]; then
        header="${CLYELLOW}WARNING:"
        message="${header} ${message}${CLNC}"
    # DEBUG
    elif [[ "$level" -eq "$LOG_DEBUG" ]]; then
        header="[DEBUG]: "
        message="${header} ${message}"
        # Skip debug messages if DEBUG is not true
        if [[ "$DEBUG" != true ]]; then
            return
        fi
    # INFO
    elif [[ "$level" -eq "$LOG_INFO" ]] && [[ -n "$color" ]]; then
        message="${color}${message}${CLNC}"
    fi

    echo "$message" >&3 # redirect to original stdout
}


# Function: Logging utility for stdout only. Wrapper for logging()
# $1: message
# $2: color (OPTIONAL)
logging_stdout() {
    logging ${LOG_INFO} "$@"
}


# Function: List all network interfaces
# return: array of interfaces [interfacename:ipaddress]
list_all_interfaces() {
    logging_stdout "Available network:"
    declare -A values
    for iface in $(ip -o link show | awk -F': ' '{print $2}'); do  # | grep -v lo
        ipaddr=$(ip -4 -o addr show "$iface" | awk '{printf "%s ", $4}')
        # Check if ipaddr is empty
        if [[ -z "$ipaddr" ]]; then
            ipaddr="(NO IP)"
        fi
        values["$iface"]="$ipaddr"
    done
    declare -p values
}


# Function: List network interfaces with desired filtered
list_interfaces_filter() {
    ret=$(list_all_interfaces)
    eval "$ret"
    for filter in "$@"; do
       unset "values[$filter]"
    done
    declare -p values
}


# Function: Delete existing default route
del_route() {
    logging_stdout "Search for existing routes"
    iface=$(ip route | grep default | awk '{print $5}')
    if [[ -n "$iface" ]]; then
        ipaddr=$(ip route | grep default | awk '{print $3}')
        logging_stdout "Detected route via $iface and delete it."
        $SUDO ip route del default via "$ipaddr" dev "$iface"
    else
        logging_stdout "No old route find."
    fi
}


# Generic function to read from stdin using a specified function
# $1: function name to call
# $2..$n-1: parameters to pass to the function (OPTIONAL)
# $n: message to display for input prompt
read_stdin() {
    local args=("$@")
    local n=${#args[@]}
    local type="${args[0]}"
    local func="${args[1]}"
    local message="${args[$((n-1))]}"
    local params=()
    if (( n > 3 )); then
        params=("${args[@]:2:$((n-2))}")  # all middle params
    fi
    logging_stdout "" # Empty line

    # TYPE: Yes/No prompt
    if [[ "$type" -eq "$TYPE_YN" ]]; then
        read -p "-> $message (yes/no): " sel_inx
        # Case insensitive comparison
        if [[ "${sel_inx,,}" == "yes" || "${sel_inx,,}" == "y" || -z "$sel_inx" ]]; then
            printf true
        else
            printf false
        fi
        return
    fi

    # TYPE: QA prompt
    if [[ "$type" -eq "$TYPE_QA" ]]; then
        read -p "-> $message: " sel_inx
        printf '%s\n' "$sel_inx"
        return
    fi

    # TYPE: Selection prompt
    # TYPE_SEL
    ret=$($func ${params[*]})
    eval "$ret"

    # Make an indexed array of keys (unsorted)
    keys=("${!values[@]}")
    for i in "${!keys[@]}"; do
        key=${keys[$i]}
        val=${values[$key]}
        logging_stdout "[$i] $key : $val"
    done
    # Check if there are any keys to select
    if (( ${#keys[@]} == 0 )); then
        logging ${LOG_WARN} "No available options to select."
    fi

    read -p "-> $message (#NUM): " sel_inx
    # ensure it's a non-empty integer (non-negative)
    if ! [[ "$sel_inx" =~ ^[0-9]+$ ]]; then
        logging ${LOG_ERROR} "Invalid selection: not a number."
        exit 1
    fi
    if (( sel_inx < 0 || sel_inx >= ${#keys[@]} )); then
        logging ${LOG_ERROR} "Invalid selection. out of range."
        exit 1
    fi

    # logging ${LOG_DEBUG} "Sel: $sel_inx, key: ${keys["$sel_inx"]}, val: ${values["${keys["$sel_inx"]}"]}"
    printf '%s\n' "${keys["$sel_inx"]}"
}

# Check root/sudo privileges
SUDO=""
if [[ "$EUID" -ne 0 ]]; then
    if command -v sudo >/dev/null 2>&1; then
        SUDO="sudo"
    else
        logging ${LOG_ERROR} "Please run as root (e.g., with sudo) and try again."
        exit 1
    fi
fi

# Role selection
ret=$(read_stdin $TYPE_YN "Auto detect the role? Enter 'no' to select manually.")
if [[ "$ret" == true ]]; then
    logging_stdout "Auto-detecting role based on architecture..."
    # Detect platform
    arch=$(uname -m)
    if [[ "$arch" == "x86_64" ]]; then
        role=${ROLE_SERVER}
    else
        role=${ROLE_CLIENT}
    fi
else
    role=$(read_stdin $TYPE_QA "Select role (${ROLE_SERVER}/${ROLE_CLIENT})")
fi
logging_stdout "Role: ${role,,}" ${CLGREEN}

# Role: Server
if [[ "${role,,}" == "${ROLE_SERVER,,}" ]]; then
    logging_stdout "Acting as Internet provider (PC)."

    # Install required packages
    if ! command -v iptables >/dev/null 2>&1; then
        logging_stdout "Installing iptables package..."
        $SUDO apt-get update
        $SUDO apt-get install -y iptables
    fi

    # Try to detect internet interface
    inet_if=$(ip route get 8.8.8.8 2>/dev/null | awk '{for(i=1;i<=NF;i++) if ($i=="dev") print $(i+1); exit}')
    if [[ -n "$inet_if" ]]; then
        logging_stdout "[*] Detected internet interface: $inet_if"
    else
        logging ${LOG_WARN} "Could not auto-detect internet interface."
        # List all interfaces except lo
        inet_if=$(read_stdin $TYPE_SEL list_interfaces_filter lo "Select Internet interface")
        logging_stdout "Selected: $inet_if"
    fi

    # Now list interfaces except lo and internet one
    lan_if=$(read_stdin $TYPE_SEL list_interfaces_filter lo "$inet_if" "Select the interface connected to eLinux")

    logging_stdout "Enabling IP forwarding and configuring NAT..."
    $SUDO sysctl -w net.ipv4.ip_forward=1
    $SUDO iptables -t nat -A POSTROUTING -o "$inet_if" -j MASQUERADE
    $SUDO iptables -A FORWARD -i "$lan_if" -o "$inet_if" -j ACCEPT
    $SUDO iptables -A FORWARD -i "$inet_if" -o "$lan_if" -m state --state RELATED,ESTABLISHED -j ACCEPT

    logging_stdout "[OK] NAT configuration complete. eLinux can now route internet through this machine."

# Role: Client
elif [[ "${role,,}" == "${ROLE_CLIENT,,}" ]]; then
    logging_stdout "Acting as Client (eLinux BOARD)."

    # Delete existing default route
    # TODO: deleting the route may causes issue incase of multiple interfaces. Need better handling.
    del_route

    pc_if=$(read_stdin $TYPE_SEL list_interfaces_filter lo "Select interface connected to PC")
    pc_ip=$(ip -4 -o addr show "$pc_if" | awk '{printf "%s ", $4}')
    pc_ip_mask=$(echo "$pc_ip" | awk -F'/' '{print $2}' | tr -d ' ')
    case "$pc_ip_mask" in
    "24")
        pc_ip_range=$(echo "$pc_ip" | cut -d '.' -f 1,2,3)".xxx"
        pc_ip_regex="^($(echo "$pc_ip" | cut -d '.' -f 1,2,3))(\.(25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)){1}$"
        ;;
    "16")
        pc_ip_range=$(echo "$pc_ip" | cut -d '.' -f 1,2)".xxx.xxx"
        pc_ip_regex="^($(echo "$pc_ip" | cut -d '.' -f 1,2))(\.(25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)){2}$"
        ;;
    esac

    while true; do
        # Prompt the user to enter an IP address
        read -p "Enter the IP address of the PC's interface (e.g., $pc_ip_range): " pc_ip

        # Check if the IP address matches the regex pattern
        if [[ $pc_ip =~ $pc_ip_regex ]]; then
            logging_stdout "The IP address $pc_ip is in the correct range ($pc_ip_range)."
            logging_stdout "Pinging $pc_ip..."
            if ping -c 2 "$pc_ip" >/dev/null; then
                logging_stdout "[OK] PC is reachable." ${CLGREEN}
                break
            else
                logging ${LOG_WARN} "Cannot reach $pc_ip. Please try again."
            fi
        else
            logging ${LOG_ERROR} "Invalid IP format. Please try again."
        fi
    done

    logging_stdout "Adding default route via $pc_ip..."
    $SUDO ip route add default via "$pc_ip" dev "$pc_if" || logging ${LOG_WARN} "Route may already exist."

    logging_stdout "Setting DNS to 8.8.8.8"
    # TODO: Wouldn't it be better tobe appended?
    echo "nameserver 8.8.8.8" | $SUDO tee /etc/resolv.conf > /dev/null

    logging_stdout "Testing internet connectivity..."
    if ping -c 2 8.8.8.8 >/dev/null; then
        logging_stdout "[OK] Internet access successful. (ping to 8.8.8.8 succeeded)."
    else
        logging ${LOG_ERROR} "Internet access failed."
        logging_stdout "Troubleshooting tips:"
        logging_stdout "  - Check that the PC has internet via selected interface."
        logging_stdout "  - Confirm that iptables rules are applied correctly on PC."
        logging_stdout "  - Check cable or USB link between PC and eLinux."
        logging_stdout "  - Ensure correct gateway IP ($pc_ip) and interface ($pc_if) are used."
    fi
else
    logging ${LOG_ERROR} "Unknown role: $role"
    exit 1
fi

logging_stdout "Setup the ${role} successfully."

exec 3>&- # Stop redirecting
# End
