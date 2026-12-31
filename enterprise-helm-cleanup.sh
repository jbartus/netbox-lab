kubectl -n netbox delete netboxenterprise netbox-managed
for chart in netbox-enterprise netbox-enterprise-crds-redis netbox-enterprise-crds-pgo netbox-enterprise-crds; do
  helm -n netbox uninstall $chart
done
kubectl delete namespace netbox
