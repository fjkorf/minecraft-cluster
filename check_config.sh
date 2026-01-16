#!/bin/bash
echo "=== BungeeCord Network Configuration Validator ==="
echo "Checking all critical configuration keys..."
echo ""

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

check_key() {
    local service=$1
    local key=$2
    local expected=$3
    local description=$4
    
    if [ "$service" = "bungeecord" ]; then
        value=$(docker exec bungeecord grep -i "^$key:" /server/config.yml 2>/dev/null | head -1 | sed 's/.*: //' | tr -d ' \r')
    else
        value=$(docker inspect $service --format='{{range .Config.Env}}{{println .}}{{end}}' | grep "^$key=" | cut -d'=' -f2)
    fi
    
    if [ -z "$value" ]; then
        echo -e "${RED}❌ MISSING${NC} $description"
        echo "   Service: $service | Key: $key"
        return 1
    elif [ "$value" = "$expected" ]; then
        echo -e "${GREEN}✅ CORRECT${NC} $description"
        echo "   Service: $service | Value: $value"
        return 0
    else
        echo -e "${YELLOW}⚠️  MISMATCH${NC} $description"
        echo "   Service: $service | Expected: '$expected' | Got: '$value'"
        return 2
    fi
}

echo "=== BUNGEECORD CONFIG ==="
check_key "bungeecord" "online_mode" "false" "BungeeCord online_mode"
check_key "bungeecord" "ip_forward" "true" "IP forwarding enabled"
check_key "bungeecord" "forge_support" "false" "Forge support disabled"
check_key "bungeecord" "prevent_proxy_connections" "false" "Proxy connections allowed"

echo ""
echo "=== BACKEND SERVERS ==="
for server in mc_hub mc_alpha mc_beta; do
    echo "--- $server ---"
    check_key "$server" "ONLINE_MODE" "false" "Minecraft online_mode"
    check_key "$server" "BUNGEECORD" "true" "BungeeCord mode enabled"
    check_key "$server" "PREVENT_PROXY_CONNECTIONS" "false" "Proxy connections allowed"
    check_key "$server" "ENFORCE_SECURE_PROFILE" "false" "Secure profile disabled"
    
    # Get actual port from config
    port=$(docker inspect $server --format='{{range .Config.Env}}{{println .}}{{end}}' | grep "^SERVER_PORT=" | cut -d'=' -f2)
    if [ -n "$port" ]; then
        echo -e "${GREEN}✅ Port${NC} Server port configured: $port"
    else
        echo -e "${RED}❌ Port${NC} SERVER_PORT not configured"
    fi
done

echo ""
echo "=== NETWORK CONNECTIVITY ==="
# Check if BungeeCord config points to correct ports
echo "Checking BungeeCord server definitions:"
docker exec bungeecord grep -A2 "servers:" /server/config.yml | grep -E "(motd|address|restricted)" | while read line; do
    if echo "$line" | grep -q "address:"; then
        server_name=$(docker exec bungeecord grep -B5 "$line" /server/config.yml | grep -E "^\s+\w+:" | head -1 | tr -d ': ')
        address=$(echo "$line" | sed 's/.*address: //')
        echo -n "  $server_name -> $address: "
        
        # Extract host and port
        host=$(echo $address | cut -d: -f1)
        port=$(echo $address | cut -d: -f2)
        
        # Test connection
        if docker exec bungeecord timeout 2 nc -z $host $port >/dev/null 2>&1; then
            echo -e "${GREEN}✅ Reachable${NC}"
        else
            echo -e "${RED}❌ Unreachable${NC}"
        fi
    fi
done

echo ""
echo "=== PORT CONFIGURATIONS ==="
echo "Service -> Container Port : Host Port"
docker ps --format "table {{.Names}}\t{{.Ports}}" | grep -E "(mc_|bungee)" | while read line; do
    name=$(echo $line | awk '{print $1}')
    ports=$(echo $line | cut -d' ' -f2-)
    echo "  $name: $ports"
done

echo ""
echo "=== CRITICAL SETTINGS SUMMARY ==="
critical_errors=0

# BungeeCord must have online_mode=false
if docker exec bungeecord grep -q "^online_mode: true" /server/config.yml 2>/dev/null; then
    echo -e "${RED}❌ CRITICAL: BungeeCord online_mode should be FALSE${NC}"
    critical_errors=$((critical_errors+1))
fi

# All backend servers must have online_mode=false
for server in mc_hub mc_alpha mc_beta; do
    if docker exec $server grep -q "^online-mode=true" /data/server.properties 2>/dev/null; then
        echo -e "${RED}❌ CRITICAL: $server online-mode should be FALSE${NC}"
        critical_errors=$((critical_errors+1))
    fi
done

# BungeeCord must have ip_forward=true
if ! docker exec bungeecord grep -q "^ip_forward: true" /server/config.yml 2>/dev/null; then
    echo -e "${RED}❌ CRITICAL: BungeeCord ip_forward should be TRUE${NC}"
    critical_errors=$((critical_errors+1))
fi

# Check if servers are reachable from BungeeCord
echo ""
echo "Testing connectivity from BungeeCord to all servers:"
reachable_servers=0
total_servers=0

docker exec bungeecord grep "address:" /server/config.yml | while read line; do
    address=$(echo $line | sed 's/.*address: //')
    host=$(echo $address | cut -d: -f1)
    port=$(echo $address | cut -d: -f2)
    total_servers=$((total_servers+1))
    
    if docker exec bungeecord timeout 3 nc -z $host $port >/dev/null 2>&1; then
        echo -e "  ${GREEN}✅ $host:$port is reachable${NC}"
        reachable_servers=$((reachable_servers+1))
    else
        echo -e "  ${RED}❌ $host:$port is NOT reachable${NC}"
    fi
done

echo ""
echo "=== VALIDATION RESULTS ==="
if [ $critical_errors -eq 0 ] && [ $reachable_servers -eq $total_servers ]; then
    echo -e "${GREEN}✅ All critical configurations are correct!${NC}"
    echo "All $total_servers servers are reachable from BungeeCord."
else
    echo -e "${YELLOW}⚠️  Issues found:${NC}"
    echo "  - Critical errors: $critical_errors"
    echo "  - Reachable servers: $reachable_servers/$total_servers"
    echo ""
    echo "Common fixes:"
    echo "  1. Ensure ALL servers have online-mode=false"
    echo "  2. Ensure BungeeCord has ip_forward=true"
    echo "  3. Check port mappings in docker-compose.yml"
    echo "  4. Verify network connectivity between containers"
fi
