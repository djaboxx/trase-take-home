output "cluster_name" {
  value = module.eks.cluster_name
}

output "region" {
  value = var.region
}

output "kubeconfig_command" {
  description = "Writes a kubeconfig entry that uses short-lived IAM tokens."
  value       = "aws eks update-kubeconfig --name ${module.eks.cluster_name} --region ${var.region}"
}

output "argocd_port_forward" {
  description = "Open the Argo CD UI at http://localhost:8080 (user: admin)."
  value       = "kubectl -n argocd port-forward svc/argocd-server 8080:80"
}

output "argocd_admin_password_command" {
  value = "kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d"
}
