# AKS Managed Blue-Green Node Pool Upgrade

This repo is a small PowerShell-based example of the AKS blue-green node pool upgrade flow described in the Microsoft Learn article below:

- https://learn.microsoft.com/en-us/azure/aks/blue-green-node-pool-upgrade

The repo currently contains one bootstrap script, [setup.ps1](c:/Users/ryanpeters/Documents/Git/aks-blue-green-managed/setup.ps1), which creates:

- A resource group
- An AKS cluster
- A user node pool configured with the `BlueGreen` upgrade strategy

Blue-green upgrades are still a preview feature. You should expect temporary double capacity during the upgrade window, and you need the `aks-preview` Azure CLI extension installed.

## Prerequisites

- Azure CLI 2.64.0 or later
- The `aks-preview` extension installed and updated
- Enough Azure quota for the node pool to temporarily double during the upgrade
- `kubectl` installed if you want to validate workload placement during the soak period

Install the preview extension:

```powershell
az extension add --name aks-preview
az extension update --name aks-preview
```

## 1. Create the sample cluster and node pool

Run the existing setup script:

```powershell
.\setup.ps1
```

That script creates a user pool named `userpool` with these blue-green settings:

- `--upgrade-strategy bluegreen`
- `--drain-timeout-bg 10`
- `--batch-soak-duration 5`
- `--drain-batch-size 50%`
- `--final-soak-duration 30`

## 2. Deploy a sample workload onto the blue pool

Apply the included nginx workload manifest:

```powershell
kubectl apply -f .\workload.yaml
```

The deployment is configured to:

- Run 4 nginx replicas
- Schedule only onto nodes in the `userpool` user node pool
- Enforce one pod per node using hostname-based spread and required pod anti-affinity

Verify placement:

```powershell
kubectl get pods -o wide -l app=nginx
kubectl get nodes -l agentpool=userpool
```

## 3. Check what versions the control plane can upgrade to

The control plane must be upgraded before the node pool. Check the cluster-level upgrade targets first:

```powershell
az aks get-upgrades `
    --resource-group rg-aks-bluegreen `
    --name aksbluegreen `
    --output table
```

## 4. Upgrade the control plane first

Replace `1.34` with a version returned by `az aks get-upgrades`.

```powershell
az aks upgrade `
    --resource-group rg-aks-bluegreen `
    --name aksbluegreen `
    --kubernetes-version 1.34 `
    --control-plane-only `
    --yes
```

Confirm the control plane version and wait for the cluster update to complete:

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

## 5. Check what versions the pool can upgrade to

Use this script block to see valid target versions for the node pool:

```powershell
az aks nodepool get-upgrades `
    --resource-group rg-aks-bluegreen `
    --cluster-name aksbluegreen `
    --nodepool-name userpool
```

## 6. Start a blue-green upgrade for the pool

Replace `1.34` with a version returned by `az aks nodepool get-upgrades`.

```powershell
az aks nodepool upgrade `
    --resource-group rg-aks-bluegreen `
    --cluster-name aksbluegreen `
    --nodepool-name userpool `
    --kubernetes-version 1.34 `
    --yes
```

Because `userpool` was created with the blue-green upgrade strategy, this minimal command uses the pool's existing blue-green settings.

## 7. Watch the upgrade and validate workloads

Use the following commands while AKS drains blue nodes and reschedules pods onto the green pool:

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

During the `finalSoakDuration`, validate that:

- Pods are scheduling correctly on the new pool
- Application health checks pass
- PDB-constrained workloads drain cleanly
- Node labels and taints still match your workload requirements

## 8. Resume after a pause or cancellation

If you pause the upgrade, rerun the upgrade command with the same target Kubernetes version. The AKS guidance notes that when resuming a paused blue-green upgrade, you can change blue-green timing settings, but you can't change the upgrade strategy or target Kubernetes version.

```powershell
az aks nodepool upgrade `
    --resource-group rg-aks-bluegreen `
    --cluster-name aksbluegreen `
    --nodepool-name userpool `
    --kubernetes-version 1.33 `
    --yes
```

If you do want to override the pool settings for a specific run, add the blue-green timing flags back to the upgrade command.

## 9. Pause or cancel the upgrade

If validation fails or you want to stop the rollout during the soak window, abort the active node pool operation:

```powershell
az aks nodepool operation-abort `
    --resource-group rg-aks-bluegreen `
    --cluster-name aksbluegreen `
    --nodepool-name userpool
```

## 10. Roll back to the previous pool state

Rollback is only available during the final soak period after the upgrade has been canceled.

```powershell
az aks nodepool rollback `
    --resource-group rg-aks-bluegreen `
    --cluster-name aksbluegreen `
    --nodepool-name userpool
```

You can also inspect rollback candidates with:

```powershell
az aks nodepool get-rollback-versions `
    --resource-group rg-aks-bluegreen `
    --cluster-name aksbluegreen `
    --nodepool-name userpool `
    --output table
```

## Upgrade Steps

After the `` command is invoked for a 50% batch size on 4 nodes in the pool:

- All 4 nodes marked as `Ready,SchedulingDisabled`
- 4 new nodes come online as `Ready` with version 1.33
- 2 nodes are drained, waiting for 5 minutes for batch soak
- 

## Notes

- The control plane version must always be equal to or greater than the node pool version, so upgrade the control plane first.
- Blue-green upgrades support Kubernetes version upgrades and node image upgrades.
- The old blue pool is removed after the final soak period completes successfully.
- There is no `maxUnavailable` behavior for blue-green upgrades because AKS creates a parallel green pool instead of replacing nodes in place.
- This sample uses a user node pool. The same upgrade model also supports system pools in preview.