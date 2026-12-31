#!/bin/bash

license=$(grep enterprise_license_id terraform.tfvars | awk '{print $3}' | sed 's/"//g')
repo=oci://registry.enterprise.netboxlabs.com/netbox-enterprise/stable-v2

# note: the username is ignored, only the license id matters
helm registry login registry.enterprise.netboxlabs.com --username ignored --password-stdin <<< $license

# the crd charts go first, the last chart is the operator
for chart in netbox-enterprise-crds netbox-enterprise-crds-pgo netbox-enterprise-crds-redis netbox-enterprise; do
  helm install $chart $repo/$chart --version 2.7.0 --namespace netbox --create-namespace
done

# the operator builds netbox from this resource
curl -sL https://netboxlabs.com/docs/files/helm/examples/netbox-managed.yaml | sed 's/namespace: default/namespace: netbox/' | kubectl apply -f -

kubectl -n netbox wait --for=condition=Ready netboxenterprise/netbox-managed --timeout=20m

echo -n "admin / "
kubectl -n netbox get secret netbox-managed-netbox-superuser -o jsonpath="{.data.password}" | base64 --decode

echo # newline
echo "kubectl -n netbox port-forward svc/netbox-managed-netbox 8080:80"
