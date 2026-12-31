#!/bin/bash
##########################################################################
# If not stated otherwise in this file or this component's LICENSE
# file the following copyright and licenses apply:
#
# Copyright 2025 RDK Management
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
# http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
##########################################################################

EROUTER_IF=erouter0
STATUS_PORT=8088
AGENT_PORT=8087
MONITOR_PORT=8090
loop=1
EROUTER_IP4=""
EROUTER_IP6=""

log_msg()
{
    echo "tdk_firewall_service.sh: $*"
}

# Restore individual legacy iptables rules without creating duplicates.
ensure_iptables_port()
{
    tool=$1
    port=$2
    if ! "$tool" -C INPUT -i "$EROUTER_IF" -p tcp --dport "$port" -j ACCEPT 2>/dev/null; then
        "$tool" -I INPUT -i "$EROUTER_IF" -p tcp --dport "$port" -j ACCEPT || \
            log_msg "Failed to restore $tool TCP/$port"
    fi
}

ensure_iptables_rules()
{
    for port in "$STATUS_PORT" "$AGENT_PORT" "$MONITOR_PORT"; do
        ensure_iptables_port iptables "$port"
        ensure_iptables_port ip6tables "$port"
    done
}

# nft tables/chains may be absent while the platform rebuilds its firewall.
# A tagged rule is inserted at the beginning of the existing INPUT chain.
ensure_nft_loopback()
{
    family=$1
    tag="TDK_LOOPBACK_${family}"
    chain=$(nft -a list chain "$family" filter INPUT 2>/dev/null) || {
        log_msg "Missing $family filter INPUT; retrying later"
        return 1
    }

    # Reuse either our tagged rule or an existing general loopback ACCEPT.
    if printf '%s\n' "$chain" | grep -F "comment \"$tag\"" >/dev/null; then
        return 0
    fi
    if printf '%s\n' "$chain" | grep -E 'iifname "lo".* accept([[:space:]]|$)' >/dev/null; then
        return 0
    fi

    if nft insert rule "$family" filter INPUT iifname "lo" counter accept comment "$tag"; then
        log_msg "Restored NFTables $family loopback"
    else
        log_msg "Failed to restore NFTables $family loopback"
        return 1
    fi
}

ensure_nft_port()
{
    family=$1
    port=$2
    tag="TDK_TCP_${port}_${family}"
    chain=$(nft -a list chain "$family" filter INPUT 2>/dev/null) || {
        log_msg "Missing $family filter INPUT; retrying later"
        return 1
    }

    if printf '%s\n' "$chain" | grep -F "comment \"$tag\"" >/dev/null; then
        return 0
    fi
    if printf '%s\n' "$chain" | grep -E "iifname \"$EROUTER_IF\".*tcp dport $port([[:space:]]|$).*accept" >/dev/null; then
        return 0
    fi

    if nft insert rule "$family" filter INPUT iifname "$EROUTER_IF" tcp dport "$port" counter accept comment "$tag"; then
        log_msg "Restored NFTables $family TCP/$port"
    else
        log_msg "Failed to restore NFTables $family TCP/$port"
        return 1
    fi
}

ensure_nft_rules()
{
    if ! command -v nft >/dev/null 2>&1; then
        log_msg "NFTables selected but nft command unavailable"
        return 1
    fi
    for family in ip ip6; do
        ensure_nft_loopback "$family"
        for port in "$STATUS_PORT" "$AGENT_PORT" "$MONITOR_PORT"; do
            ensure_nft_port "$family" "$port"
        done
    done
}

start_firewall_service()
{
    while :; do
        if [ "$(syscfg get nft_enable 2>/dev/null)" = "1" ]; then
            ensure_nft_rules
        else
            ensure_iptables_rules
        fi
        sleep "$CHECK_INTERVAL"
    done
}

start_firewall_service

