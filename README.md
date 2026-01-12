# Ceph Cluster Deployment Scripts

Simple scripts to deploy a Ceph cluster on Ubuntu nodes.

## Quick Start

### 1. Configure Nodes

Edit `config.sh` to set your node IPs:

```bash
MON_NODES=("10.103.11.243" "10.103.11.244" "10.103.11.245")
OSD_NODES=("10.103.11.243" "10.103.11.244" "10.103.11.245")
MGR_NODES=("10.103.11.243")
```

### 2. Prepare Prerequisites

Run once to set up SSH, users, and hostnames:

```bash
./prepare_prerequisites.sh
```

This script will:
- Rename nodes to `node1`, `node2`, `node3` (fixes CRUSH map issues)
- Configure SSH keys for ubuntu and ceph users
- Install required packages
- Configure time sync

### 3. Deploy Cluster

```bash
./ubuntu_ceph_manual_deploy.sh
```

### 4. Check Status

```bash
./check_ceph_status.sh
```

### 5. Fix Issues (if needed)

```bash
./fix_cluster_issues.sh
```

Auto-detects and fixes:
- PG inactive/undersized issues
- OSD down problems
- Monitor issues
- Clock skew
- MGR/MDS failures

## Key Scripts

| Script | Purpose |
|--------|---------|
| `config.sh` | Cluster configuration |
| `prepare_prerequisites.sh` | One-time setup |
| `ubuntu_ceph_manual_deploy.sh` | Deploy Ceph cluster |
| `check_ceph_status.sh` | Check cluster health |
| `fix_cluster_issues.sh` | Auto-fix common issues |

## Requirements

- Ubuntu 20.04+ nodes
- SSH access to all nodes
- Passwordless sudo on all nodes
- At least one extra disk per OSD node

## Common Issues

### PG Inactive/Undersized
**Cause**: Same hostname on all nodes  
**Fix**: Run `prepare_prerequisites.sh` (auto-renames to node1/node2/node3)

### OSD Won't Start
**Cause**: Disk not available  
**Check**: `lsblk` on each node

### SSH Permission Denied
**Fix**: Manually copy SSH key:
```bash
ssh-copy-id ubuntu@10.103.11.xxx
```

## Configuration

Edit `config.sh` to customize:
- Node IPs
- OSD disk paths
- Network settings
- Dashboard password
- Pool replica settings

## Support

Check logs:
```bash
journalctl -u ceph-mon@node1 -f
journalctl -u ceph-osd@0 -f
```
