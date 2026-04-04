#!/bin/bash

# VM Inventory Report Generator - Optimized Parallel Version
OUTPUT_FILE="vm-inventory-$(date +%Y%m%d-%H%M%S).html"
JSON_FILE="vm-inventory-$(date +%Y%m%d-%H%M%S).json"

# Test mode - set to 1 to only process first 8 servers
TEST_MODE=${1:-0}
# Concurrency limit - default to 8
MAX_CONCURRENT=${2:-8}

# Initialize totals
TOTAL_VMS=0
TOTAL_VCPUS=0
TOTAL_RAM=0
TOTAL_STORAGE=0
TOTAL_NICS=0

# Start HTML document
cat > "$OUTPUT_FILE" << HTMLEOF
<!DOCTYPE html>
<html>
<head>
    <title>VM Inventory Report</title>
    <style>
        body { font-family: Arial, sans-serif; margin: 20px; }
        h1, h2 { color: #333; }
        table { border-collapse: collapse; width: 100%; margin: 10px 0; }
        th, td { border: 1px solid #ddd; padding: 8px; text-align: left; }
        th { background-color: #2c3e50; color: white; }
        tr:nth-child(even) { background-color: #f8f9fa; }
        tr:nth-child(odd) { background-color: #ffffff; }
        tr:hover { background-color: #e3f2fd; }
        .server-section { margin: 20px 0; }
        .totals { background-color: #e8f4f8; padding: 15px; margin: 20px 0; }
        .capacity-row { background-color: #e1f5fe !important; }
        .utilization-row { background-color: #fff8e1 !important; }
        .total-row { background-color: #f3e5f5 !important; font-weight: bold; }
        .server-index { background-color: #f8f9fa; padding: 15px; margin: 20px 0; border: 1px solid #ddd; }
        .server-index a { margin-right: 15px; text-decoration: none; color: #007bff; }
        .server-index a:hover { text-decoration: underline; }
    </style>
</head>
<body>
    <h1>VM Inventory Report</h1>
    <p>Generated on: $(date)</p>
    <p><small>* indicates estimated storage values (50GB per disk)</small></p>
HTMLEOF

# Get server list and apply test mode if enabled
SERVER_LIST=$((grep ^service- corp.ooma.com | awk '{print $1".corp.ooma.com"}'; grep ^service- scl.ooma.com | awk '{print $1".scl.ooma.com"}') | egrep -v "tftp|es|rhel|-k|git|mystery|http|mgmt" | sort -V)
if [ "$TEST_MODE" = "1" ]; then
    echo "Running in TEST MODE - processing first 8 servers only"
    SERVER_LIST=$(echo "$SERVER_LIST" | head -8)
fi

# Add server index section
echo '    <div class="server-index">' >> "$OUTPUT_FILE"
echo '        <h3>Server Index:</h3>' >> "$OUTPUT_FILE"
echo -n '        ' >> "$OUTPUT_FILE"
for host in $SERVER_LIST; do
    echo -n "<a href=\"#$host\">$host</a>" >> "$OUTPUT_FILE"
done
echo '' >> "$OUTPUT_FILE"
echo '    </div>' >> "$OUTPUT_FILE"

# Function to process a single server
process_server() {
    local host=$1
    local temp_file="/tmp/vm-report-$host.tmp"
    
    echo "Processing $host..."
    
    # Get all VMs (running and shutoff) - with SSH options to avoid password prompts
    ALL_VMS=$(ssh -o ConnectTimeout=10 -o BatchMode=yes -o StrictHostKeyChecking=no -i ~/.ssh/id_rsa root@$host "virsh list --name --all" 2>/dev/null | grep -v '^$')
    
    if [ -z "$ALL_VMS" ]; then
        echo "0:0:0:0:0:0:0:0:0:0:0:0:0:0:0:" > "$temp_file"
        return
    fi
    
    VM_COUNT=$(echo "$ALL_VMS" | grep -v '^$' | wc -l)
    
    # Initialize server totals
    HOST_VCPUS_RUNNING=0
    HOST_RAM_RUNNING=0
    HOST_STORAGE_RUNNING=0
    HOST_NICS_RUNNING=0
    HOST_VCPUS_SHUTOFF=0
    HOST_RAM_SHUTOFF=0
    HOST_STORAGE_SHUTOFF=0
    HOST_NICS_SHUTOFF=0
    RUNNING_COUNT=0
    SHUTOFF_COUNT=0
    
    # Start server section
    cat > "$temp_file" << HTMLEOF2
    <div class="server-section" id="$host">
        <h2>$host ($VM_COUNT VMs)</h2>
        <table>
            <tr>
                <th>VM Name</th>
                <th>State</th>
                <th>vCPUs</th>
                <th>RAM (GB)</th>
                <th>Storage (GB)</th>
                <th>NICs</th>
            </tr>
HTMLEOF2
    
    # Get all VM data in one SSH session to avoid connection issues
    VM_DATA=$(ssh -o ConnectTimeout=10 -o BatchMode=yes -o StrictHostKeyChecking=no root@$host '
        for vm in $(virsh list --name --all); do
            if [ -n "$vm" ]; then
                state=$(virsh domstate "$vm" 2>/dev/null || echo "unknown")
                vcpus=$(virsh dominfo "$vm" 2>/dev/null | grep "CPU(s):" | awk "{print \$2}" || echo "1")
                ram_kb=$(virsh dominfo "$vm" 2>/dev/null | grep "Max memory:" | awk "{print \$3}" || echo "1048576")
                nics=$(virsh domiflist "$vm" 2>/dev/null | grep -v "^Interface" | grep -v "^---------" | grep -v "^$" | wc -l || echo "1")
                
                # Get actual disk sizes using ls
                disk_gb=0
                disk_paths=$(virsh domblklist "$vm" 2>/dev/null | grep -E "\.(qcow2|raw|img)" | awk "{print \$2}")
                for disk_path in $disk_paths; do
                    if [ -n "$disk_path" ] && [ "$disk_path" != "-" ]; then
                        size_bytes=$(ls -l "$disk_path" 2>/dev/null | awk "{print \$5}" || echo "0")
                        if [ "$size_bytes" -gt 0 ]; then
                            size_gb=$((size_bytes / 1024 / 1024 / 1024))
                            disk_gb=$((disk_gb + size_gb))
                        fi
                    fi
                done
                
                # If no actual sizes, estimate based on disk count
                if [ "$disk_gb" -eq 0 ]; then
                    disk_count=$(virsh domblklist "$vm" 2>/dev/null | tail -n +3 | grep -v "^$" | grep -v "^-$" | wc -l || echo "1")
                    disk_gb=$((disk_count * 50))
                fi
                
                echo "$vm:$state:$vcpus:$ram_kb:$disk_gb:$nics"
            fi
        done
    ' 2>/dev/null)
    
    # Process each VM from the collected data
    while IFS=':' read -r vm VM_STATE VM_VCPUS VM_RAM_KB VM_STORAGE_GB VM_NICS; do
        if [ -z "$vm" ]; then continue; fi
        
        # Validate numeric values
        if [[ ! "$VM_VCPUS" =~ ^[0-9]+$ ]]; then VM_VCPUS=1; fi
        if [[ ! "$VM_RAM_KB" =~ ^[0-9]+$ ]]; then VM_RAM_KB=1048576; fi
        if [[ ! "$VM_STORAGE_GB" =~ ^[0-9]+$ ]]; then VM_STORAGE_GB=50; fi
        if [[ ! "$VM_NICS" =~ ^[0-9]+$ ]]; then VM_NICS=1; fi
        
        VM_RAM_GB=$((VM_RAM_KB / 1024 / 1024))
        
        # Storage is already calculated in SSH session
        VM_STORAGE_ESTIMATED=false
        
        # Update host totals based on VM state
        if [ "$VM_STATE" = "running" ]; then
            HOST_VCPUS_RUNNING=$((HOST_VCPUS_RUNNING + VM_VCPUS))
            HOST_RAM_RUNNING=$((HOST_RAM_RUNNING + VM_RAM_GB))
            HOST_STORAGE_RUNNING=$((HOST_STORAGE_RUNNING + VM_STORAGE_GB))
            HOST_NICS_RUNNING=$((HOST_NICS_RUNNING + VM_NICS))
            RUNNING_COUNT=$((RUNNING_COUNT + 1))
        else
            HOST_VCPUS_SHUTOFF=$((HOST_VCPUS_SHUTOFF + VM_VCPUS))
            HOST_RAM_SHUTOFF=$((HOST_RAM_SHUTOFF + VM_RAM_GB))
            HOST_STORAGE_SHUTOFF=$((HOST_STORAGE_SHUTOFF + VM_STORAGE_GB))
            HOST_NICS_SHUTOFF=$((HOST_NICS_SHUTOFF + VM_NICS))
            SHUTOFF_COUNT=$((SHUTOFF_COUNT + 1))
        fi
        
        # Format storage display with asterisk if estimated
        if [ "$VM_STORAGE_ESTIMATED" = "true" ]; then
            VM_STORAGE_DISPLAY="${VM_STORAGE_GB}*"
        else
            VM_STORAGE_DISPLAY="$VM_STORAGE_GB"
        fi
        
        # Add VM row to temp file
        cat >> "$temp_file" << HTMLEOF3
            <tr>
                <td>$vm</td>
                <td>$VM_STATE</td>
                <td>$VM_VCPUS</td>
                <td>$VM_RAM_GB</td>
                <td>$VM_STORAGE_DISPLAY</td>
                <td>$VM_NICS</td>
            </tr>
HTMLEOF3

        # Store VM data for JSON (will be collected later)
        VM_JSON_DATA="/tmp/vm-data-$host-$vm.tmp"
        cat > "$VM_JSON_DATA" << VMJSONEOF
{
  "name": "$vm",
  "state": "$VM_STATE",
  "vcpus": $VM_VCPUS,
  "ram_gb": $VM_RAM_GB,
  "storage_gb": $VM_STORAGE_GB,
  "storage_estimated": $VM_STORAGE_ESTIMATED,
  "nics": $VM_NICS
}
VMJSONEOF
    done <<< "$VM_DATA"
    
    # Complete JSON file with VM data - collect all VMs first
    JSON_TEMP="/tmp/vm-json-$host.tmp"
    ALL_VM_JSON=""
    VM_COUNT_ACTUAL=0
    
    while IFS= read -r vm; do
        if [ -z "$vm" ]; then continue; fi
        
        VM_JSON_DATA="/tmp/vm-data-$host-$vm.tmp"
        if [ -f "$VM_JSON_DATA" ]; then
            if [ $VM_COUNT_ACTUAL -gt 0 ]; then
                ALL_VM_JSON="$ALL_VM_JSON,
"
            fi
            ALL_VM_JSON="$ALL_VM_JSON$(cat "$VM_JSON_DATA" | sed 's/^/    /')"
            rm "$VM_JSON_DATA"
            VM_COUNT_ACTUAL=$((VM_COUNT_ACTUAL + 1))
        fi
    done <<< "$ALL_VMS"
    
    # Write complete server JSON
    cat > "$JSON_TEMP" << JSONEOF
{
  "hostname": "$host",
  "server_capacity": {
    "vcpus": $SERVER_VCPUS,
    "ram_gb": $SERVER_RAM_GB,
    "storage_gb": $SERVER_STORAGE_GB
  },
  "vm_totals": {
    "running": {
      "count": $RUNNING_COUNT,
      "vcpus": $HOST_VCPUS_RUNNING,
      "ram_gb": $HOST_RAM_RUNNING,
      "storage_gb": $HOST_STORAGE_RUNNING,
      "nics": $HOST_NICS_RUNNING
    },
    "shutoff": {
      "count": $SHUTOFF_COUNT,
      "vcpus": $HOST_VCPUS_SHUTOFF,
      "ram_gb": $HOST_RAM_SHUTOFF,
      "storage_gb": $HOST_STORAGE_SHUTOFF,
      "nics": $HOST_NICS_SHUTOFF
    },
    "total": {
      "count": $VM_COUNT,
      "vcpus": $TOTAL_USED_VCPUS,
      "ram_gb": $TOTAL_USED_RAM,
      "storage_gb": $TOTAL_USED_STORAGE,
      "nics": $((HOST_NICS_RUNNING + HOST_NICS_SHUTOFF))
    }
  },
  "utilization": {
    "vcpu_percent": $VCPU_UTIL,
    "ram_percent": $RAM_UTIL,
    "storage_percent": $STORAGE_UTIL
  },
  "vms": [
$ALL_VM_JSON
  ]
}
JSONEOF
    
    # Get server capacity information
    SERVER_CPUS=$(ssh root@$host "nproc" 2>/dev/null || echo "0")
    SERVER_VCPUS=$((SERVER_CPUS * 2))  # 1 CPU = 2 vCPU
    SERVER_RAM_KB=$(ssh root@$host "grep MemTotal /proc/meminfo | awk '{print \$2}'" 2>/dev/null || echo "0")
    SERVER_RAM_GB=$((SERVER_RAM_KB / 1024 / 1024))
    SERVER_STORAGE_GB=$(ssh root@$host "df -BG /ssd 2>/dev/null | tail -1 | awk '{print \$2}' | tr -d 'G'" 2>/dev/null || echo "0")
    
    # Calculate utilization percentages
    TOTAL_USED_VCPUS=$((HOST_VCPUS_RUNNING + HOST_VCPUS_SHUTOFF))
    TOTAL_USED_RAM=$((HOST_RAM_RUNNING + HOST_RAM_SHUTOFF))
    TOTAL_USED_STORAGE=$((HOST_STORAGE_RUNNING + HOST_STORAGE_SHUTOFF))
    
    VCPU_UTIL=0
    RAM_UTIL=0
    STORAGE_UTIL=0
    if [ "$SERVER_VCPUS" -gt 0 ]; then VCPU_UTIL=$(((TOTAL_USED_VCPUS * 100) / SERVER_VCPUS)); fi
    if [ "$SERVER_RAM_GB" -gt 0 ]; then RAM_UTIL=$(((TOTAL_USED_RAM * 100) / SERVER_RAM_GB)); fi
    if [ "$SERVER_STORAGE_GB" -gt 0 ]; then STORAGE_UTIL=$(((TOTAL_USED_STORAGE * 100) / SERVER_STORAGE_GB)); fi
    
    # Determine utilization row color based on highest utilization
    MAX_UTIL=$VCPU_UTIL
    if [ "$RAM_UTIL" -gt "$MAX_UTIL" ]; then MAX_UTIL=$RAM_UTIL; fi
    if [ "$STORAGE_UTIL" -gt "$MAX_UTIL" ]; then MAX_UTIL=$STORAGE_UTIL; fi
    
    UTIL_COLOR="#fff8e1"  # Default yellow
    if [ "$MAX_UTIL" -gt 95 ]; then
        UTIL_COLOR="#ffebee"  # Red
    elif [ "$MAX_UTIL" -gt 85 ]; then
        UTIL_COLOR="#fff3e0"  # Orange
    elif [ "$MAX_UTIL" -gt 75 ]; then
        UTIL_COLOR="#fff8e1"  # Yellow
    fi
    
    # Close server table and add server totals
    cat >> "$temp_file" << HTMLEOF4
        </table>
        <h3>Server Resource Summary:</h3>
        <table style="width: 80%;">
            <tr><th>Status</th><th>VMs</th><th>vCPUs</th><th>RAM (GB)</th><th>Storage (GB)</th><th>NICs</th></tr>
            <tr><td>Running</td><td>$RUNNING_COUNT</td><td>$HOST_VCPUS_RUNNING</td><td>$HOST_RAM_RUNNING</td><td>$HOST_STORAGE_RUNNING</td><td>$HOST_NICS_RUNNING</td></tr>
            <tr><td>Shutoff</td><td>$SHUTOFF_COUNT</td><td>$HOST_VCPUS_SHUTOFF</td><td>$HOST_RAM_SHUTOFF</td><td>$HOST_STORAGE_SHUTOFF</td><td>$HOST_NICS_SHUTOFF</td></tr>
            <tr class="total-row"><td>VM Total</td><td>$VM_COUNT</td><td>$TOTAL_USED_VCPUS</td><td>$TOTAL_USED_RAM</td><td>$TOTAL_USED_STORAGE</td><td>$((HOST_NICS_RUNNING + HOST_NICS_SHUTOFF))</td></tr>
            <tr class="capacity-row"><td>Server Capacity</td><td>-</td><td>$SERVER_VCPUS</td><td>$SERVER_RAM_GB</td><td>$SERVER_STORAGE_GB</td><td>-</td></tr>
            <tr class="utilization-row" style="background-color: $UTIL_COLOR !important;"><td>Utilization %</td><td>-</td><td>$VCPU_UTIL%</td><td>$RAM_UTIL%</td><td>$STORAGE_UTIL%</td><td>-</td></tr>
        </table>
    </div>
HTMLEOF4
    echo "$VM_COUNT:$HOST_VCPUS_RUNNING:$HOST_RAM_RUNNING:$HOST_STORAGE_RUNNING:$HOST_NICS_RUNNING:$HOST_VCPUS_SHUTOFF:$HOST_RAM_SHUTOFF:$HOST_STORAGE_SHUTOFF:$HOST_NICS_SHUTOFF:$RUNNING_COUNT:$SHUTOFF_COUNT:$SERVER_VCPUS:$SERVER_RAM_GB:$SERVER_STORAGE_GB:$host" >> "$temp_file"
    
    # Create JSON data for this server
    JSON_TEMP="/tmp/vm-json-$host.tmp"
    cat > "$JSON_TEMP" << JSONEOF
{
  "hostname": "$host",
  "server_capacity": {
    "vcpus": $SERVER_VCPUS,
    "ram_gb": $SERVER_RAM_GB,
    "storage_gb": $SERVER_STORAGE_GB
  },
  "vm_totals": {
    "running": {
      "count": $RUNNING_COUNT,
      "vcpus": $HOST_VCPUS_RUNNING,
      "ram_gb": $HOST_RAM_RUNNING,
      "storage_gb": $HOST_STORAGE_RUNNING,
      "nics": $HOST_NICS_RUNNING
    },
    "shutoff": {
      "count": $SHUTOFF_COUNT,
      "vcpus": $HOST_VCPUS_SHUTOFF,
      "ram_gb": $HOST_RAM_SHUTOFF,
      "storage_gb": $HOST_STORAGE_SHUTOFF,
      "nics": $HOST_NICS_SHUTOFF
    },
    "total": {
      "count": $VM_COUNT,
      "vcpus": $TOTAL_USED_VCPUS,
      "ram_gb": $TOTAL_USED_RAM,
      "storage_gb": $TOTAL_USED_STORAGE,
      "nics": $((HOST_NICS_RUNNING + HOST_NICS_SHUTOFF))
    }
  },
  "utilization": {
    "vcpu_percent": $VCPU_UTIL,
    "ram_percent": $RAM_UTIL,
    "storage_percent": $STORAGE_UTIL
  },
  "vms": [
JSONEOF

    # Add VMs to JSON with proper comma handling
    VM_FIRST=true
    while IFS= read -r vm; do
        if [ -z "$vm" ]; then continue; fi
        
        # Get VM data (this will be populated in the main VM loop)
        VM_JSON_DATA="/tmp/vm-data-$host-$vm.tmp"
        
    done <<< "$ALL_VMS"
}

# Process servers in parallel with adjustable concurrency limit
PIDS=()
CURRENT_JOBS=0

echo "Processing servers with concurrency limit: $MAX_CONCURRENT"

for host in $SERVER_LIST; do
    # Wait if we've reached the concurrent limit
    if [ $CURRENT_JOBS -ge $MAX_CONCURRENT ]; then
        # Wait for any job to complete
        wait -n
        CURRENT_JOBS=$((CURRENT_JOBS - 1))
    fi
    
    process_server "$host" &
    PIDS+=($!)
    CURRENT_JOBS=$((CURRENT_JOBS + 1))
done

# Wait for all remaining background processes to complete
echo "Waiting for all servers to complete..."
for pid in "${PIDS[@]}"; do
    wait $pid
done

# Collect results and calculate totals
TOTAL_RUNNING_VMS=0
TOTAL_SHUTOFF_VMS=0
TOTAL_RUNNING_VCPUS=0
TOTAL_SHUTOFF_VCPUS=0
TOTAL_RUNNING_RAM=0
TOTAL_SHUTOFF_RAM=0
TOTAL_RUNNING_STORAGE=0
TOTAL_SHUTOFF_STORAGE=0
TOTAL_RUNNING_NICS=0
TOTAL_SHUTOFF_NICS=0
TOTAL_SERVER_VCPUS=0
TOTAL_SERVER_RAM=0
TOTAL_SERVER_STORAGE=0

for host in $SERVER_LIST; do
    temp_file="/tmp/vm-report-$host.tmp"
    if [ -f "$temp_file" ]; then
        # Extract totals from last line
        TOTALS=$(tail -1 "$temp_file")
        VM_COUNT=$(echo "$TOTALS" | cut -d: -f1)
        HOST_VCPUS_RUNNING=$(echo "$TOTALS" | cut -d: -f2)
        HOST_RAM_RUNNING=$(echo "$TOTALS" | cut -d: -f3)
        HOST_STORAGE_RUNNING=$(echo "$TOTALS" | cut -d: -f4)
        HOST_NICS_RUNNING=$(echo "$TOTALS" | cut -d: -f5)
        HOST_VCPUS_SHUTOFF=$(echo "$TOTALS" | cut -d: -f6)
        HOST_RAM_SHUTOFF=$(echo "$TOTALS" | cut -d: -f7)
        HOST_STORAGE_SHUTOFF=$(echo "$TOTALS" | cut -d: -f8)
        HOST_NICS_SHUTOFF=$(echo "$TOTALS" | cut -d: -f9)
        RUNNING_COUNT=$(echo "$TOTALS" | cut -d: -f10)
        SHUTOFF_COUNT=$(echo "$TOTALS" | cut -d: -f11)
        SERVER_VCPUS=$(echo "$TOTALS" | cut -d: -f12)
        SERVER_RAM_GB=$(echo "$TOTALS" | cut -d: -f13)
        SERVER_STORAGE_GB=$(echo "$TOTALS" | cut -d: -f14)
        
        # Update global totals
        TOTAL_VMS=$((TOTAL_VMS + VM_COUNT))
        TOTAL_RUNNING_VMS=$((TOTAL_RUNNING_VMS + RUNNING_COUNT))
        TOTAL_SHUTOFF_VMS=$((TOTAL_SHUTOFF_VMS + SHUTOFF_COUNT))
        TOTAL_RUNNING_VCPUS=$((TOTAL_RUNNING_VCPUS + HOST_VCPUS_RUNNING))
        TOTAL_SHUTOFF_VCPUS=$((TOTAL_SHUTOFF_VCPUS + HOST_VCPUS_SHUTOFF))
        TOTAL_RUNNING_RAM=$((TOTAL_RUNNING_RAM + HOST_RAM_RUNNING))
        TOTAL_SHUTOFF_RAM=$((TOTAL_SHUTOFF_RAM + HOST_RAM_SHUTOFF))
        TOTAL_RUNNING_STORAGE=$((TOTAL_RUNNING_STORAGE + HOST_STORAGE_RUNNING))
        TOTAL_SHUTOFF_STORAGE=$((TOTAL_SHUTOFF_STORAGE + HOST_STORAGE_SHUTOFF))
        TOTAL_RUNNING_NICS=$((TOTAL_RUNNING_NICS + HOST_NICS_RUNNING))
        TOTAL_SHUTOFF_NICS=$((TOTAL_SHUTOFF_NICS + HOST_NICS_SHUTOFF))
        TOTAL_SERVER_VCPUS=$((TOTAL_SERVER_VCPUS + SERVER_VCPUS))
        TOTAL_SERVER_RAM=$((TOTAL_SERVER_RAM + SERVER_RAM_GB))
        TOTAL_SERVER_STORAGE=$((TOTAL_SERVER_STORAGE + SERVER_STORAGE_GB))
        
        # Append server content (excluding totals line)
        head -n -1 "$temp_file" >> "$OUTPUT_FILE"
        rm "$temp_file"
    fi
done

# Calculate overall utilization
TOTAL_USED_VCPUS=$((TOTAL_RUNNING_VCPUS + TOTAL_SHUTOFF_VCPUS))
TOTAL_USED_RAM=$((TOTAL_RUNNING_RAM + TOTAL_SHUTOFF_RAM))
TOTAL_USED_STORAGE=$((TOTAL_RUNNING_STORAGE + TOTAL_SHUTOFF_STORAGE))

OVERALL_VCPU_UTIL=0
OVERALL_RAM_UTIL=0
OVERALL_STORAGE_UTIL=0
if [ "$TOTAL_SERVER_VCPUS" -gt 0 ]; then OVERALL_VCPU_UTIL=$(((TOTAL_USED_VCPUS * 100) / TOTAL_SERVER_VCPUS)); fi
if [ "$TOTAL_SERVER_RAM" -gt 0 ]; then OVERALL_RAM_UTIL=$(((TOTAL_USED_RAM * 100) / TOTAL_SERVER_RAM)); fi
if [ "$TOTAL_SERVER_STORAGE" -gt 0 ]; then OVERALL_STORAGE_UTIL=$(((TOTAL_USED_STORAGE * 100) / TOTAL_SERVER_STORAGE)); fi

# Determine overall utilization row color
OVERALL_MAX_UTIL=$OVERALL_VCPU_UTIL
if [ "$OVERALL_RAM_UTIL" -gt "$OVERALL_MAX_UTIL" ]; then OVERALL_MAX_UTIL=$OVERALL_RAM_UTIL; fi
if [ "$OVERALL_STORAGE_UTIL" -gt "$OVERALL_MAX_UTIL" ]; then OVERALL_MAX_UTIL=$OVERALL_STORAGE_UTIL; fi

OVERALL_UTIL_COLOR="#fff8e1"  # Default yellow
if [ "$OVERALL_MAX_UTIL" -gt 95 ]; then
    OVERALL_UTIL_COLOR="#ffebee"  # Red
elif [ "$OVERALL_MAX_UTIL" -gt 85 ]; then
    OVERALL_UTIL_COLOR="#fff3e0"  # Orange
elif [ "$OVERALL_MAX_UTIL" -gt 75 ]; then
    OVERALL_UTIL_COLOR="#fff8e1"  # Yellow
fi

# Create JSON output
cat > "$JSON_FILE" << JSONSTART
{
  "report_generated": "$(date -Iseconds)",
  "test_mode": $TEST_MODE,
  "infrastructure_summary": {
    "running_vms": {
      "count": $TOTAL_RUNNING_VMS,
      "vcpus": $TOTAL_RUNNING_VCPUS,
      "ram_gb": $TOTAL_RUNNING_RAM,
      "storage_gb": $TOTAL_RUNNING_STORAGE,
      "nics": $TOTAL_RUNNING_NICS
    },
    "shutoff_vms": {
      "count": $TOTAL_SHUTOFF_VMS,
      "vcpus": $TOTAL_SHUTOFF_VCPUS,
      "ram_gb": $TOTAL_SHUTOFF_RAM,
      "storage_gb": $TOTAL_SHUTOFF_STORAGE,
      "nics": $TOTAL_SHUTOFF_NICS
    },
    "total_vms": {
      "count": $TOTAL_VMS,
      "vcpus": $TOTAL_USED_VCPUS,
      "ram_gb": $TOTAL_USED_RAM,
      "storage_gb": $TOTAL_USED_STORAGE,
      "nics": $((TOTAL_RUNNING_NICS + TOTAL_SHUTOFF_NICS))
    },
    "total_capacity": {
      "vcpus": $TOTAL_SERVER_VCPUS,
      "ram_gb": $TOTAL_SERVER_RAM,
      "storage_gb": $TOTAL_SERVER_STORAGE
    },
    "overall_utilization": {
      "vcpu_percent": $OVERALL_VCPU_UTIL,
      "ram_percent": $OVERALL_RAM_UTIL,
      "storage_percent": $OVERALL_STORAGE_UTIL
    }
  },
  "servers": [
JSONSTART

# Add server JSON data with manual comma handling
FIRST_SERVER=true
for host in $SERVER_LIST; do
    json_temp="/tmp/vm-json-$host.tmp"
    if [ -f "$json_temp" ]; then
        if [ "$FIRST_SERVER" = "false" ]; then
            echo "," >> "$JSON_FILE"
        fi
        cat "$json_temp" >> "$JSON_FILE"
        rm "$json_temp"
        FIRST_SERVER=false
    fi
done

# Close JSON file
cat >> "$JSON_FILE" << JSONEND
  ]
}
JSONEND

# Add totals section
cat >> "$OUTPUT_FILE" << 'HTMLEOF4'
    <div class="totals">
        <h2>Infrastructure Summary</h2>
        <table style="width: 80%;">
            <tr><th>Status</th><th>VMs</th><th>vCPUs</th><th>RAM (GB)</th><th>Storage (GB)</th><th>NICs</th></tr>
HTMLEOF4

cat >> "$OUTPUT_FILE" << HTMLEOF5
            <tr><td>Running VMs</td><td>$TOTAL_RUNNING_VMS</td><td>$TOTAL_RUNNING_VCPUS</td><td>$TOTAL_RUNNING_RAM</td><td>$TOTAL_RUNNING_STORAGE</td><td>$TOTAL_RUNNING_NICS</td></tr>
            <tr><td>Shutoff VMs</td><td>$TOTAL_SHUTOFF_VMS</td><td>$TOTAL_SHUTOFF_VCPUS</td><td>$TOTAL_SHUTOFF_RAM</td><td>$TOTAL_SHUTOFF_STORAGE</td><td>$TOTAL_SHUTOFF_NICS</td></tr>
            <tr class="total-row"><td>VM Total</td><td>$TOTAL_VMS</td><td>$TOTAL_USED_VCPUS</td><td>$TOTAL_USED_RAM</td><td>$TOTAL_USED_STORAGE</td><td>$((TOTAL_RUNNING_NICS + TOTAL_SHUTOFF_NICS))</td></tr>
            <tr class="capacity-row"><td>Server Capacity</td><td>-</td><td>$TOTAL_SERVER_VCPUS</td><td>$TOTAL_SERVER_RAM</td><td>$TOTAL_SERVER_STORAGE</td><td>-</td></tr>
            <tr class="utilization-row" style="background-color: $OVERALL_UTIL_COLOR !important;"><td>Overall Utilization</td><td>-</td><td>$OVERALL_VCPU_UTIL%</td><td>$OVERALL_RAM_UTIL%</td><td>$OVERALL_STORAGE_UTIL%</td><td>-</td></tr>
        </table>
    </div>
</body>
</html>
HTMLEOF5

if [ "$TEST_MODE" = "1" ]; then
    echo "TEST MODE: Reports generated with first 8 servers only (concurrency: $MAX_CONCURRENT):"
    echo "  HTML: $OUTPUT_FILE"
    echo "  JSON: $JSON_FILE"
else
    echo "Reports generated (concurrency: $MAX_CONCURRENT):"
    echo "  HTML: $OUTPUT_FILE"
    echo "  JSON: $JSON_FILE"
fi
echo "Open HTML with: firefox $OUTPUT_FILE"
