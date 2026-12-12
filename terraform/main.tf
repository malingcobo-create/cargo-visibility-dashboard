terraform {
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
  }
}

provider "azurerm" {
  features {}
}

resource "azurerm_resource_group" "main" {
  name     = "rg-cargo-demo"
  location = "southafricanorth"
}
variable "db_password" {
  type      = string
  sensitive = true
}

resource "azurerm_mysql_flexible_server" "main" {
  name                   = "mysql-cargo-malil"
  resource_group_name    = azurerm_resource_group.main.name
  location               = azurerm_resource_group.main.location
  administrator_login    = "cargoadmin"
  administrator_password = var.db_password
  sku_name               = "B_Standard_B1ms"
  version                = "8.0.21"

  storage {
    size_gb = 20
  }
}

resource "azurerm_mysql_flexible_database" "cargo" {
  name                = "cargo_demo"
  resource_group_name = azurerm_resource_group.main.name
  server_name         = azurerm_mysql_flexible_server.main.name
  charset             = "utf8mb4"
  collation           = "utf8mb4_unicode_ci"
}
variable "my_ip" {
  type = string
}

resource "azurerm_mysql_flexible_server_firewall_rule" "my_pc" {
  name                = "my-pc"
  resource_group_name = azurerm_resource_group.main.name
  server_name         = azurerm_mysql_flexible_server.main.name
  start_ip_address    = var.my_ip
  end_ip_address      = var.my_ip
}

resource "azurerm_mysql_flexible_server_firewall_rule" "azure_services" {
  name                = "allow-azure-services"
  resource_group_name = azurerm_resource_group.main.name
  server_name         = azurerm_mysql_flexible_server.main.name
  start_ip_address    = "0.0.0.0"
  end_ip_address      = "0.0.0.0"
}
resource "azurerm_service_plan" "main" {
  name                = "plan-cargo-demo"
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
  os_type             = "Linux"
  sku_name            = "B1"
}

resource "azurerm_linux_web_app" "main" {
  name                = "app-cargo-malil"
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
  service_plan_id     = azurerm_service_plan.main.id

  site_config {
    app_command_line = "gunicorn --bind=0.0.0.0 --timeout 600 app:app"
    application_stack {
      python_version = "3.12"
    }
  }

  app_settings = {
    DB_HOST                        = azurerm_mysql_flexible_server.main.fqdn
    DB_USER                        = "cargoadmin"
    CARGO_DB_PASSWORD              = var.db_password
    SCM_DO_BUILD_DURING_DEPLOYMENT = "true"
    APPLICATIONINSIGHTS_CONNECTION_STRING = azurerm_application_insights.main.connection_string
  }
}

output "app_url" {
  value = "https://${azurerm_linux_web_app.main.default_hostname}"
}
variable "alert_email" {
  type = string
}

resource "azurerm_monitor_action_group" "email" {
  name                = "ag-cargo-email"
  resource_group_name = azurerm_resource_group.main.name
  short_name          = "cargoalert"

  email_receiver {
    name          = "owner"
    email_address = var.alert_email
  }
    sms_receiver {
    name         = "owner-sms"
    country_code = "27"
    phone_number = var.alert_phone
  }
}

resource "azurerm_monitor_metric_alert" "errors" {
  name                = "alert-cargo-5xx"
  resource_group_name = azurerm_resource_group.main.name
  scopes              = [azurerm_linux_web_app.main.id]
  description         = "Dashboard returned server errors"
  severity            = 2
  frequency           = "PT1M"
  window_size         = "PT5M"

  criteria {
    metric_namespace = "Microsoft.Web/sites"
    metric_name      = "Http5xx"
    aggregation      = "Total"
    operator         = "GreaterThan"
    threshold        = 2
  }

  action {
    action_group_id = azurerm_monitor_action_group.email.id
  }
}
resource "azurerm_log_analytics_workspace" "main" {
  name                = "log-cargo-demo"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  sku                 = "PerGB2018"
  retention_in_days   = 30
  daily_quota_gb      = 0.5
}

resource "azurerm_application_insights" "main" {
  name                = "appi-cargo-demo"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  workspace_id        = azurerm_log_analytics_workspace.main.id
  application_type    = "web"
}

resource "azurerm_monitor_diagnostic_setting" "web_app" {
  name                       = "diag-web-app"
  target_resource_id         = azurerm_linux_web_app.main.id
  log_analytics_workspace_id = azurerm_log_analytics_workspace.main.id

  enabled_log {
    category = "AppServiceHTTPLogs"
  }
  enabled_log {
    category = "AppServiceConsoleLogs"
  }
  enabled_log {
    category = "AppServiceAppLogs"
  }
  enabled_log {
    category = "AppServicePlatformLogs"
  }
}
variable "alert_phone" {
  type = string
}
resource "azurerm_application_insights_standard_web_test" "uptime" {
  name                    = "uptime-cargo-dashboard"
  resource_group_name     = azurerm_resource_group.main.name
  location                = azurerm_resource_group.main.location
  application_insights_id = azurerm_application_insights.main.id
  geo_locations           = ["emea-nl-ams-azr", "emea-fr-pra-edge"]
  frequency               = 600
  timeout                 = 30
  enabled                 = true
  retry_enabled           = true

  request {
    url = "https://${azurerm_linux_web_app.main.default_hostname}/"
  }
}
resource "azurerm_monitor_metric_alert" "uptime" {
  name                = "alert-cargo-uptime"
  resource_group_name = azurerm_resource_group.main.name
  scopes              = [azurerm_application_insights.main.id]
  description         = "Dashboard failed its uptime check"
  severity            = 1
  frequency           = "PT5M"
  window_size         = "PT15M"

  criteria {
    metric_namespace = "microsoft.insights/components"
    metric_name      = "availabilityResults/availabilityPercentage"
    aggregation      = "Average"
    operator         = "LessThan"
    threshold        = 90
  }

  action {
    action_group_id = azurerm_monitor_action_group.email.id
  }

  depends_on = [azurerm_application_insights_standard_web_test.uptime]
}
resource "azurerm_monitor_metric_alert" "slow" {
  name                = "alert-cargo-slow"
  resource_group_name = azurerm_resource_group.main.name
  scopes              = [azurerm_application_insights.main.id]
  description         = "Dashboard is responding slowly"
  severity            = 2
  frequency           = "PT5M"
  window_size         = "PT15M"

  criteria {
    metric_namespace = "microsoft.insights/components"
    metric_name      = "requests/duration"
    aggregation      = "Average"
    operator         = "GreaterThan"
    threshold        = 5000
  }

  action {
    action_group_id = azurerm_monitor_action_group.email_only.id
  }
}
resource "azurerm_monitor_action_group" "email_only" {
  name                = "ag-cargo-email-only"
  resource_group_name = azurerm_resource_group.main.name
  short_name          = "cargomail"

  email_receiver {
    name          = "owner"
    email_address = var.alert_email
  }
}