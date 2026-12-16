#!/bin/bash
set -eo pipefail

if [[ $# != 1 || ( $1 != create && $1 != delete ) ]]; then
    echo "Использование: $0 create | delete" >&2
    exit 2
fi

folder_id=$(yc config get folder-id)
folder=$(yc resource-manager folder get --id "$folder_id" --format json | jq -er '.name')
zone=ru-central1-d
network="$folder-network"
subnet="$folder-subnet"
vm="$folder-docker-engine"
disk="$vm-boot-disk"
key="$HOME/.ssh/$vm"

check_keys() {
    local file missing=0
    for file in "$key" "$key.pub"; do
        if [[ ! -f "$file" ]]; then
            echo "Нет файла SSH-ключа: $file" >&2
            missing=1
        fi
    done
    return "$missing"
}

exists() {
    local names
    names=$(yc "$1" "$2" list --format json | jq -r '.[].name') || {
        echo "Не удалось проверить ресурс $3" >&2
        exit 1
    }
    grep -Fxq "$3" <<< "$names"
}

create() {
    local service=$1 resource=$2 name=$3
    shift 3

    if exists "$service" "$resource" "$name"; then
        echo "Уже есть: $name"
        return 0
    fi

    if ! yc "$service" "$resource" create --name "$name" "$@" >/dev/null; then
        echo "Не удалось создать $name" >&2
        exit 1
    fi
    echo "Создано: $name"
}

delete() {
    local service=$1 resource=$2 name=$3
    if ! exists "$service" "$resource" "$name"; then
        echo "Уже отсутствует: $name"
        return 0
    fi

    if ! yc "$service" "$resource" delete --name "$name" >/dev/null; then
        echo "Не удалось удалить $name" >&2
        exit 1
    fi
    echo "Удалено: $name"
}

echo "Каталог: $folder"
if [[ $1 == create ]]; then
    check_keys
    cd "$(dirname "$0")"

    create vpc network "$network"
    create vpc subnet "$subnet" --network-name "$network" \
        --zone "$zone" --range 192.168.10.0/24

    create compute disk "$disk" --zone "$zone" --type network-ssd --size 25 \
        --source-image-family container-optimized-image --source-image-folder-id standard-images

    create compute instance "$vm" --hostname "$vm" --zone "$zone" \
        --platform standard-v3 --cores 2 --core-fraction 20 --memory 8 --preemptible \
        --use-boot-disk "disk-name=$disk,auto-delete=true" \
        --network-interface "subnet-name=$subnet,nat-ip-version=ipv4" \
        --ssh-key "$key.pub" --metadata-from-file docker-compose=docker-compose.yaml

    ip=$(yc compute instance get --name "$vm" --format json |
        jq -r '.network_interfaces[0].primary_v4_address.one_to_one_nat.address // empty')
    if [[ -z "$ip" ]]; then
        echo "У машины $vm нет публичного IP. Проверь её состояние в yc compute instance list." >&2
        exit 1
    fi
    echo "ssh -i ~/.ssh/$vm yc-user@$ip"
    echo "http://$ip:8080"
else
    delete compute instance "$vm"
    delete compute disk "$disk"
    delete vpc subnet "$subnet"
    delete vpc network "$network"
fi
