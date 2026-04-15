$group      = "rg-aks-bluegreen"
$location   = "eastus2"
$cluster    = "aksbluegreen"
$nodePool   = "userpool"
$k8sVersion = "1.32"

# install / update the aks-preview extension
az extension add -n aks-preview
az extension update -n aks-preview

# create resource group
az group create -n $group -l $location

# create cluster (system node pool uses default rolling strategy)
az aks create `
    -g $group `
    -n $cluster `
    -l $location `
    --kubernetes-version $k8sVersion `
    --node-count 1 `
    --generate-ssh-keys

# add a user node pool configured for blue-green upgrades
az aks nodepool add `
    -g $group `
    --cluster-name $cluster `
    -n $nodePool `
    --kubernetes-version $k8sVersion `
    --node-count 4 `
    --upgrade-strategy bluegreen `
    --drain-timeout-bg 10 `
    --batch-soak-duration 5 `
    --drain-batch-size 50% `
    --final-soak-duration 30

# fetch credentials
az aks get-credentials -g $group -n $cluster --overwrite-existing

Write-Host "`nCluster ready. Node pool '$nodePool' configured with blue-green upgrade strategy."