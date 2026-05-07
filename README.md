# AKS Managed Blue-Green Node Pool Upgrade

This repo is a small PowerShell-based example of the current AKS blue-green node pool upgrade flow. It provisions a cluster, adds a user node pool that uses the `BlueGreen` upgrade strategy, and includes a sample workload you can use to watch pods move from the blue pool to the green pool during an upgrade.

The repo contains:

- `setup.ps1` to create the resource group, AKS cluster, and blue-green-enabled user pool
- `workload.yaml` to deploy an nginx workload pinned to the `userpool` node pool

Blue-green node pool upgrades are still a preview capability. [Current Microsoft Learn guidance](https://learn.microsoft.com/en-us/azure/aks/blue-green-node-pool-upgrade#prerequisites) calls out the following before you use them:

- Expect temporary double capacity and corresponding cost during the upgrade window.
- Make sure your subscription has enough quota and that the region has enough available capacity.
- Install and update the `aks-preview` Azure CLI extension.
- Use Azure CLI `2.64.0` or later.
- The feature requires AKS preview API version `2025-08-02-preview` or later. In this sample, that is handled by using a current Azure CLI with the current `aks-preview` extension.
- Cluster autoscaler is recommended, but not required.

Install or update the preview extension:

```powershell
az extension add --name aks-preview
az extension update --name aks-preview
```

## 1. Create the sample cluster and node pool

Run the bootstrap script:

```powershell
.\setup.ps1
```

The current script creates:

- Resource group `rg-aks-bluegreen`
- AKS cluster `aksbluegreen`
- User node pool `userpool`
- Kubernetes version `1.34` for the cluster and user pool

The user pool is created with these blue-green settings from `setup.ps1`:

- `--upgrade-strategy bluegreen`
- `--drain-timeout-bg 5`
- `--batch-soak-duration 2`
- `--drain-batch-size 50%`
- `--final-soak-duration 5`

## 2. Deploy a sample workload onto the blue pool

Apply the included workload:

```powershell
kubectl apply -f .\workload.yaml
```

The deployment is configured to:

- Run 4 nginx replicas
- Schedule only onto nodes labeled with `agentpool=userpool`
- Keep one pod per node by combining hostname spread constraints with required pod anti-affinity

Verify initial placement:

```powershell
kubectl get pods -o wide -l app=nginx
kubectl get nodes -l agentpool=userpool
```

## 3. Check upgrade targets for the control plane

The control plane version must stay equal to or ahead of the node pool version, so check cluster upgrade targets first:

```powershell
az aks get-upgrades `
    --resource-group rg-aks-bluegreen `
    --name aksbluegreen `
    --output table
```

## 4. Upgrade the control plane first

Replace `1.35` with a version returned by `az aks get-upgrades`:

```powershell
az aks upgrade `
    --resource-group rg-aks-bluegreen `
    --name aksbluegreen `
    --kubernetes-version 1.35 `
    --control-plane-only `
    --yes
```

Confirm the control plane version and wait for the operation to finish:

```powershell
az aks show `
    --resource-group rg-aks-bluegreen `
    --name aksbluegreen `
    --output table

az aks wait `
    --resource-group rg-aks-bluegreen `
    --name aksbluegreen `
    --updated `
    --interval 30 `
    --timeout 3600
```

## 5. Check upgrade targets for the node pool

Use the node pool upgrade view to see valid targets for `userpool`:

```powershell
az aks nodepool get-upgrades `
    --resource-group rg-aks-bluegreen `
    --cluster-name aksbluegreen `
    --nodepool-name userpool
```

## 6. Start the blue-green node pool upgrade

If the pool is already configured for the blue-green strategy, the minimal command is enough. Replace `1.35` with a version returned by `az aks nodepool get-upgrades`:

```powershell
az aks nodepool upgrade `
    --resource-group rg-aks-bluegreen `
    --cluster-name aksbluegreen `
    --nodepool-name userpool `
    --kubernetes-version 1.35 `
    --yes
```

The [current AKS documentation](https://learn.microsoft.com/en-us/azure/aks/blue-green-node-pool-upgrade#start-a-blue-green-upgrade-for-an-existing-node-pool) also allows you to override blue-green settings on the upgrade command itself. For a pool that was not already configured for blue-green, include `--upgrade-strategy bluegreen`. For a paused blue-green upgrade, you can resume with the same target Kubernetes version and optionally change the blue-green timing settings, but you can't change the upgrade strategy or target Kubernetes version.

## 7. Watch the upgrade and validate workloads

Use these commands while AKS creates the green pool, drains blue nodes in batches, and reschedules workloads:

```powershell
az aks nodepool show `
    --resource-group rg-aks-bluegreen `
    --cluster-name aksbluegreen `
    --nodepool-name userpool

az aks nodepool wait `
    --resource-group rg-aks-bluegreen `
    --cluster-name aksbluegreen `
    --nodepool-name userpool `
    --updated `
    --interval 30 `
    --timeout 3600

kubectl get nodes -o wide
kubectl get pods -A -o wide
```

During the upgrade, validate that:

- Pods schedule correctly onto the green pool
- Application health checks pass
- PodDisruptionBudget-constrained workloads drain cleanly
- Node labels, taints, and annotations still match workload requirements
- Storage-backed workloads behave as expected after rescheduling

## Blue-Green Timing And Timeout Parameters

The [current AKS documentation for blue-green settings](https://learn.microsoft.com/en-us/azure/aks/blue-green-node-pool-upgrade#customize-blue-green-upgrade-properties) distinguishes between blue-green-specific timing controls and the [general CLI wait controls](https://learn.microsoft.com/en-us/cli/azure/aks/nodepool?view=azure-cli-latest#az-aks-nodepool-wait).

| Parameter | Where it applies | What it means | Allowed values / defaults | Sample value |
| --- | --- | --- | --- | --- |
| `--drain-batch-size` | `az aks nodepool add`, `update`, `upgrade` with blue-green | Number of nodes or percentage of nodes drained per batch. This is not a time-based setting. Percentages are calculated from the total number of blue nodes at the start of the upgrade, and fractional nodes are rounded up. | Non-zero integer or percentage. Default `10%`. | `50%` |
| `--drain-timeout-bg` | blue-green only | Maximum time, in minutes, to evict pods and gracefully terminate them per node during blue-green drain. AKS honors PodDisruptionBudgets during this time. If the timeout is exceeded, the upgrade fails. | `1` to `1440` minutes. Default `30` minutes. | `5` minutes |
| `--batch-soak-duration` | blue-green only | Pause time, in minutes, between drain batches so you can observe workloads before the next batch starts. | `0` to `1440` minutes. Default `15` minutes. | `2` minutes |
| `--final-soak-duration` | blue-green only | Final validation window, in minutes, after all old nodes are drained and before AKS removes the old blue pool. Rollback is only available during this period. | `0` to `10080` minutes. Default `60` minutes. | `5` minutes |
| `--drain-timeout` | general node drain option on non-blue-green upgrade paths | General pod eviction timeout. The CLI documents this as a time-based setting, and this sample does not use it because blue-green uses `--drain-timeout-bg` instead. | CLI option measured in minutes. | not used |
| `--node-soak-duration` | rolling and image upgrade flows | Wait time, in minutes, after draining a node and before reimaging and continuing. This is part of the general node pool upgrade surface, not the dedicated blue-green settings used by this sample. | CLI option measured in minutes. | not used |
| `--interval` | `az aks wait`, `az aks nodepool wait` | Polling interval, in seconds, for the wait command. | Default `30` seconds. | `30` seconds |
| `--timeout` | `az aks wait`, `az aks nodepool wait` | Maximum wait time, in seconds, for the wait command. | Default `3600` seconds for `az aks nodepool wait`. | `3600` seconds |

In this repo's current configuration, the practical effect is:

- AKS drains half of the original blue nodes per batch.
- Each node gets up to 5 minutes for pod eviction and graceful termination.
- AKS pauses 2 minutes between batches.
- After all blue nodes are drained, AKS leaves a 5-minute final soak window before removing the old pool.

With 4 nodes in `userpool` and `--drain-batch-size 50%`, AKS drains 2 nodes per batch.

## 8. Pause or cancel the upgrade

If validation fails or you want to stop the current rollout, abort the running node pool operation:

```powershell
az aks nodepool operation-abort `
    --resource-group rg-aks-bluegreen `
    --cluster-name aksbluegreen `
    --nodepool-name userpool
```

[Current Learn guidance](https://learn.microsoft.com/en-us/azure/aks/blue-green-node-pool-upgrade#pause-or-cancel-a-blue-green-upgrade) refers to this as pausing or canceling the upgrade. To resume, rerun the upgrade command with the same target Kubernetes version.

## 9. Resume a paused upgrade

Resume by rerunning the upgrade command with the same target Kubernetes version:

```powershell
az aks nodepool upgrade `
    --resource-group rg-aks-bluegreen `
    --cluster-name aksbluegreen `
    --nodepool-name userpool `
    --kubernetes-version 1.35 `
    --yes
```

If needed, add blue-green timing flags on the resume command to override the pool settings for that run.

## 10. Roll back during the final soak period

Rollback is only available after the upgrade has been canceled and while the final soak period is still active:

```powershell
az aks nodepool rollback `
    --resource-group rg-aks-bluegreen `
    --cluster-name aksbluegreen `
    --nodepool-name userpool
```

You can inspect rollback candidates with:

```powershell
az aks nodepool get-rollback-versions `
    --resource-group rg-aks-bluegreen `
    --cluster-name aksbluegreen `
    --nodepool-name userpool `
    --output table
```

[Current CLI documentation](https://learn.microsoft.com/en-us/cli/azure/aks/nodepool?view=azure-cli-latest#az-aks-nodepool-rollback) states that rollback returns the agent pool to the most recently used configuration and restores both the Kubernetes version and node image version to the previous state.

## Notes

- Blue-green upgrades currently support Kubernetes version upgrades and node image upgrades.
- Current documentation lists both user and system node pools as supported.
- `maxUnavailable` does not apply to blue-green upgrades because AKS creates a parallel green pool instead of replacing nodes in place.
- Automated rollback is not supported.
- Labels, taints, and annotations are replicated to the green pool according to the current documentation.
- The old blue pool is removed after the final soak period completes successfully.

## Links

- Blue-green node pool upgrades in AKS: https://learn.microsoft.com/en-us/azure/aks/blue-green-node-pool-upgrade
- AKS node pool CLI reference: https://learn.microsoft.com/en-us/cli/azure/aks/nodepool?view=azure-cli-latest
- AKS upgrade cluster guidance: https://learn.microsoft.com/en-us/azure/aks/upgrade-cluster
- AKS node image upgrades: https://learn.microsoft.com/en-us/azure/aks/node-image-upgrade
- AKS support policies: https://learn.microsoft.com/en-us/azure/aks/support-policies
- Azure support FAQ: https://learn.microsoft.com/en-us/azure/aks/faq
