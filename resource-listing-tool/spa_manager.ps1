#!/usr/bin/env pwsh
<#
.SYNOPSIS
    SPA Manager - Comprehensive PowerShell replacement for list_resources.sh
    Combines resource discovery, terraform generation, and import functionality
    Platform-independent and no external dependencies required

.DESCRIPTION
    It discovers SPA resources via Terraform data sources and generates Terraform configurations.

.EXAMPLE
    ./spa_manager.ps1 -DebugOutput              # Enable debug mode
    ./spa_manager.ps1 -Level INFO               # Set debug logging level (TRACE, DEBUG, INFO, WARNING, ERROR, CRITICAL)
    ./spa_manager.ps1 -List                     # Discover and list resources (with detailed individual queries)
    ./spa_manager.ps1 -List -Quick              # Discover and list resources (quick mode, list data only)
    ./spa_manager.ps1 -List -ExtractLocals      # Discover and hoist shared users / resource locations into a locals block
    ./spa_manager.ps1 -Plan                     # Run Terraform plan
    ./spa_manager.ps1 -Apply                    # Run terraform apply after plan
    ./spa_manager.ps1 -Update                   # Show terraform plan update
    ./spa_manager.ps1 -UpdateDetail             # Show terraform plan update details
    ./spa_manager.ps1 -Enable apps -Enable policies  # Enable specific features (repeat for multiple)
    ./spa_manager.ps1 -Clean                    # Clean up temporary files and generated configurations
    ./spa_manager.ps1 -Limit 10                 # Set limit for resource queries (default: no limit)
    ./spa_manager.ps1 -Test                     # Run tests only
    ./spa_manager.ps1 -Setup                    # Setup terraform environment
    ./spa_manager.ps1 -Validate                 # Validate configuration only
    ./spa_manager.ps1 -VerboseOutput            # Verbose output

.NOTES
    Author: Citrix SPA Team
    Requires: PowerShell 7+
    Requires: Terraform CLI installed and in PATH
    
    Features:
    - Cross-platform PowerShell implementation
    - No external dependencies (except terraform)
    - Comprehensive error handling and validation
    - Enhanced data collection with individual item queries for complete field data
    - Built-in testing and validation functions
    - Available features: applications, access_policies, security_groups, certificates,
        browser_mode, routing_domains, hybrid_config, terminate_access, session_policies
#>

[CmdletBinding(DefaultParameterSetName = 'Default')]
param(
    [Parameter(ParameterSetName = 'List')]
    [Alias('l')]
    [switch]$List,

    [Parameter(ParameterSetName = 'Plan')]
    [Alias('p')]
    [switch]$Plan,

    [Parameter(ParameterSetName = 'Apply')]
    [Alias('a')]
    [switch]$Apply,

    [Parameter(ParameterSetName = 'Validate')]
    [Alias('v')]
    [switch]$Validate,

    [Parameter(ParameterSetName = 'Clean')]
    [Alias('x')]
    [switch]$Clean,

    [Parameter(ParameterSetName = 'Setup')]
    [Alias('s')]
    [switch]$Setup,

    [Parameter(ParameterSetName = 'Test')]
    [Alias('t')]
    [switch]$Test,

    [Parameter(ParameterSetName = 'Update')]
    [Alias('u')]
    [switch]$Update,

    [Parameter(ParameterSetName = 'UpdateDetail')]
    [Alias('ud')]
    [switch]$UpdateDetail,

    [Parameter()]
    [Alias('d')]
    [switch]$DebugOutput,

    [Parameter()]
    [ValidateSet('TRACE', 'DEBUG', 'INFO', 'WARNING', 'ERROR', 'CRITICAL')]
    [Alias('lv')]
    [string]$Level = 'DEBUG',

    [Parameter()]
    [Alias('q')]
    [switch]$Quick,

    [Parameter()]
    [Alias('n')]
    [int]$Limit = -1,

    [Parameter()]
    [Alias('e')]
    [string[]]$Enable = @(),

    # Not a parameter set member on purpose: it composes with -List.
    [Parameter()]
    [Alias('el')]
    [switch]$ExtractLocals,

    [Parameter()]
    [switch]$VerboseOutput,

    [Parameter()]
    [string]$WorkDir = '.'
)

# Force UTF-8 for subprocess output so non-ASCII characters are not garbled on Windows.
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8

# =============================================================================
# GLOBAL CONSTANTS
# =============================================================================


# =============================================================================
# TEMPLATE CONSTANTS
# =============================================================================

# Provider Configuration Templates
$script:TERRAFORM_PROVIDER_CONFIG = @'
terraform {{
  required_providers {{
    citrixspa = {{
      source  = "registry.terraform.io/citrix/citrixspa"
      version = "1.2.2"
    }}
  }}
}}

provider "citrixspa" {{
  base_url    = var.base_url
  token_url   = var.token_url
  customer_id = var.customer_id
  suppress_asb_notifications = var.suppress_asb_notifications
  {0}
  {1}
  {2}
}}

variable "base_url" {{
  description = "SPA API Base URL"
  type        = string
  default     = "https://api.cloud.com/accessSecurity"
}}

variable "token_url" {{
  description = "CC Base URL"
  type        = string
  default     = "https://api.cloud.com"
}}

variable "customer_id" {{
  description = "Citrix Cloud Customer ID"
  type        = string
  sensitive   = true
}}

{3}

{4}

{5}

variable "suppress_asb_notifications" {{
  description = "Suppress ASB notifications during API operations"
  type        = bool
  default     = false
}}

'@

$script:AUTH_TOKEN_VARIABLES = @'
variable "auth_token" {
    description = "Citrix Cloud Auth Token"
    type        = string
    sensitive   = true
}
'@

$script:CLIENT_CREDENTIALS_VARIABLES = @'
variable "client_id" {
    description = "Citrix Cloud Client ID"
    type        = string
    sensitive   = true
}

variable "client_secret" {
    description = "Citrix Cloud Client Secret"
    type        = string
    sensitive   = true
}
'@

$script:RATE_LIMIT_VARIABLES = @'
variable "rate_limit" {
    description = "Rate limit for API requests"
    type        = number
    default     = 15
}
'@

$script:LIST_DETAILS_VARIABLES = @'
variable "fetch_details_on_list" {
    description = "Fetch detailed information on list queries"
    type        = bool
    default     = true
}
'@

# Data Source Templates
$script:DATA_SOURCE_APPLICATION = @'
data "citrixspa_application" "item" {{
  id = "{0}"
}}

output "item_data" {{
  value = data.citrixspa_application.item
}}
'@

$script:DATA_SOURCE_ACCESS_POLICY = @'
data "citrixspa_access_policy" "item" {{
  id = "{0}"
}}

output "item_data" {{
  value = data.citrixspa_access_policy.item
}}
'@

$script:DATA_SOURCE_SECURITY_GROUP = @'
data "citrixspa_security_group" "item" {{
  id = "{0}"
}}

output "item_data" {{
  value = data.citrixspa_security_group.item
}}
'@

$script:DATA_SOURCE_ROUTING_DOMAIN = @'
data "citrixspa_routing_domain" "item" {{
  fqdn = "{0}"
}}

output "item_data" {{
  value = data.citrixspa_routing_domain.item
}}
'@

$script:DATA_SOURCE_APPLICATIONS_ALL = @'
data "citrixspa_applications" "all" {{
{0}
}}

output "applications_data" {{
  value = data.citrixspa_applications.all
}}
'@

$script:DATA_SOURCE_ACCESS_POLICIES_ALL = @'
data "citrixspa_access_policies" "all" {{
{0}
}}

output "policies_data" {{
  value = data.citrixspa_access_policies.all
}}
'@

$script:DATA_SOURCE_SECURITY_GROUPS_ALL = @'
data "citrixspa_security_groups" "all" {{
{0}
}}

output "groups_data" {{
  value = data.citrixspa_security_groups.all
}}
'@

$script:DATA_SOURCE_ROUTING_DOMAINS_ALL = @'
data "citrixspa_routing_domains" "all" {{
{0}
}}

output "domains_data" {{
  value = data.citrixspa_routing_domains.all
}}
'@

$script:DATA_SOURCE_CERTIFICATES_ALL = @'
data "citrixspa_certificates" "all" {
}

output "certificates_data" {
  value = data.citrixspa_certificates.all
}
'@

$script:DATA_SOURCE_BROWSER_MODE = @'
data "citrixspa_browser_mode" "current" {
}

output "browser_mode_data" {
  value = data.citrixspa_browser_mode.current
}
'@

$script:DATA_SOURCE_HYBRID_CONFIG = @'
data "citrixspa_hybrid_config" "current" {
}

output "hybrid_config_data" {
  value = data.citrixspa_hybrid_config.current
}
'@

$script:DATA_SOURCE_TERMINATE_MACHINE_ACCESS = @'
data "citrixspa_terminate_machine_access" "all" {{
{0}
}}

output "terminate_machine_access_data" {{
  value = data.citrixspa_terminate_machine_access.all
}}
'@

$script:DATA_SOURCE_TERMINATE_USER_ACCESS = @'
data "citrixspa_terminate_user_access" "all" {{
{0}
}}

output "terminate_user_access_data" {{
  value = data.citrixspa_terminate_user_access.all
}}
'@

$script:DATA_SOURCE_SESSION_POLICY = @'
data "citrixspa_session_policy" "item" {{
  id = "{0}"
}}

output "item_data" {{
  value = data.citrixspa_session_policy.item
}}
'@

$script:DATA_SOURCE_SESSION_POLICIES_ALL = @'
data "citrixspa_session_policies" "all" {{
{0}
}}

output "session_policies_data" {{
  value = data.citrixspa_session_policies.all
}}
'@

# Resource Templates
$script:RESOURCE_APPLICATION = @'
resource "citrixspa_application" "{0}" {{
  name             = "{1}"
  type             = "{2}"{3}{4}
}}
'@

$script:RESOURCE_ACCESS_POLICY = @'
resource "citrixspa_access_policy" "{0}" {{
  name        = "{1}"{2}
}}
'@

$script:RESOURCE_SECURITY_GROUP = @'
resource "citrixspa_security_group" "{0}" {{
  name        = "{1}"
  app_ids     = {2}
  system = {{
    data_in  = "{3}"
    data_out = "{4}"
  }}
  unpublished_app = {{
    data_in  = "{5}"
    data_out = "{6}"
  }}{7}
}}
'@

$script:RESOURCE_BROWSER_MODE = @'
resource "citrixspa_browser_mode" "{0}" {{
{1}
}}
'@

$script:RESOURCE_CERTIFICATE = @'
resource "citrixspa_certificate" "{0}" {{
  certificate_name = "{1}"
  certificate      = "{2}"{3}
}}
'@

$script:RESOURCE_ROUTING_DOMAIN = @'
resource "citrixspa_routing_domain" "{0}" {{
  fqdn        = "{1}"
  type        = "{2}"{3}
}}
'@

$script:RESOURCE_TERMINATE_MACHINE_ACCESS = @'
resource "citrixspa_terminate_machine_access" "{0}" {{
    account_name  = "{1}"
    name          = "{2}"
    dns_host_name = "{3}"
    domain_name   = "{4}"
    object_id     = "{5}"
    idp_type      = "{6}"
    duration      = {7}
  }}
'@

$script:RESOURCE_TERMINATE_USER_ACCESS = @'
resource "citrixspa_terminate_user_access" "{0}" {{
  account_name  = "{1}"
  email         = "{2}"
  domain_name   = "{3}"
  object_id     = "{4}"
  idp_type      = "{5}"
  duration      = {6}
}}
'@

# Import Templates
$script:IMPORT_BLOCKS_HEADER = @'
# Terraform Import Blocks
# Generated on {0}
# 
# This file contains import blocks for existing SPA resources.
# Run 'terraform plan' to generate configuration
# or run 'terraform apply' if you already have the resource configurations.
#
# To use these import blocks:
# 1. Run 'terraform plan' to auto-generate resource configs
# 2. Or ensure your spa_resources.tf file contains the matching resource configurations
# 3. Run 'terraform apply' to import the resources into state

{1}
'@

$script:IMPORT_BLOCK = @'
import {{
  to = {0}
  id = "{1}"
}}
'@

$script:MINIMAL_IMPORT_BLOCKS_HEADER = @'
# Terraform Import Blocks
# Generated on {0}
#
# NOTE: This workspace contains only data sources (discovery queries).
# Data sources do not require importing since they are read-only queries.
#
# Available data sources:{1}
#
# To use these data sources:
#   1. Run 'terraform validate' to verify configuration
#   2. Run 'terraform plan' to see what data will be queried
#   3. Run 'terraform apply' to execute the data queries
#
# No import blocks needed - this is a comment-only file.
'@

$script:SUMMARY_REPORT = @'

# SPA Resource Management Summary
Generated on: {0}

## Resource Counts:
- Applications: {1}
- Security Groups: {2}
- Access Policies: {3}
- Session Policies: {10}
- Certificates: {4}
- Browser Modes: {5}
- Routing Domains: {6}
- Hybrid Configs: {7}
- Terminate Machine Access: {8}
- Terminate User Access: {9}

Total Resources: {11}
Importable Resources: {12}
Total Unique Names: {13}

## Generated Files:
- spa_resources.tf ({11} total, {12} importable resources - configurable fields only)
- imports.tf ({12} import blocks)

## Data Processing:
- Uses in-memory data structures (no temporary JSON files)
- Avoids character encoding issues with newlines and special characters
- Data stored directly from Terraform queries without file I/O conversion

## Usage:
1. terraform validate                                  # Validate configuration
2. terraform plan                                      # Generate config if needed
3. terraform apply                                     # Import resources and review changes

## Notes:
- Resource blocks contain configurable fields only (read-only fields excluded)
- Terminate machine access records are fully manageable resources (create/read/update/delete)
- Terminate user access records are fully manageable resources (create/read/update/delete)
- Use 'terraform plan' to auto-generate resource configurations

## Platform Compatibility:
✓ Windows, macOS, Linux
✓ PowerShell 7+ required
✓ No external dependencies beyond terraform
'@

# =============================================================================
# SCRIPT-SCOPED STATE VARIABLES
# =============================================================================

# Working directory (resolved to absolute path)
$script:WorkDir = $null

# Main directory (parent of work dir)
$script:MainDir = $null

# Set of used names for uniqueness
$script:UsedNames = [System.Collections.Generic.HashSet[string]]::new()

# Resource counts
$script:ResourceCounts = @{
    applications            = 0
    security_groups         = 0
    access_policies         = 0
    certificates            = 0
    browser_modes           = 0
    routing_domains         = 0
    hybrid_configs          = 0
    terminate_machine_access = 0
    terminate_user_access   = 0
    session_policies        = 0
}

# In-memory data storage to replace temporary JSON files
$script:ResourceData = @{
    applications            = @{}
    access_policies         = @{}
    security_groups         = @{}
    routing_domains         = @{}
    certificates            = @{}
    browser_mode            = @{}
    hybrid_config           = @{}
    terminate_machine_access = @{}
    terminate_user_access   = @{}
    session_policies        = @{}
}

# Feature aliases for enable flag
$script:FeatureAliases = @{
    applications     = @('app', 'apps', 'application', 'applications')
    access_policies  = @('policy', 'policies', 'access_policy', 'access_policies')
    routing_domains  = @('routing', 'domain', 'domains', 'routing_domain', 'routing_domains')
    browser_mode     = @('browser', 'browser_mode')
    hybrid_config    = @('hybrid', 'hybrid_config')
    certificates     = @('cert', 'certificate', 'certificates')
    security_groups  = @('group', 'groups', 'security_group', 'security_groups')
    terminate_access = @('terminate', 'terminate_access', 'terminate_machine', 'terminate_user', 'terminate_machine_access', 'terminate_user_access')
    session_policies = @('session', 'session_policy', 'session_policies')
}

# List key mapping
$script:ListKeyMapping = @{
    applications            = 'applications'
    access_policies         = 'access_policies'
    security_groups         = 'security_groups'
    routing_domains         = 'routing_domains'
    certificates            = 'certificates'
    terminate_machine_access = 'machines'
    terminate_user_access   = 'users'
    session_policies        = 'session_policies'
}

# List type mapping
$script:ListTypeMapping = @{
    applications            = 'application'
    access_policies         = 'access_policy'
    security_groups         = 'security_group'
    routing_domains         = 'routing_domain'
    certificates            = 'certificate'
    terminate_machine_access = 'machine'
    terminate_user_access   = 'users'
    session_policies        = 'session_policy'
}

# Feature flags
$script:EnableApps = $true
$script:EnablePolicies = $true
$script:EnableRoutingDomains = $true
$script:EnableBrowserMode = $false  # Disabled for now
$script:EnableHybridConfig = $true
$script:EnableCertificates = $false  # Disabled for now
$script:EnableSecurityGroups = $true
$script:EnableTerminateAccess = $true

# Details flags for individual queries
$script:DetailsForApps = $true
$script:DetailsForPolicies = $true
$script:DetailsForRoutingDomains = $false
$script:DetailsForSecurityGroups = $false
$script:DetailsForCertificates = $false
$script:DetailsForSessionPolicies = $true

# Default limit (-1 means no limit)
$script:DefaultLimit = -1
$script:LimitValue = -1

# Debug settings
$script:DebugMode = $false
$script:DebugLevel = 'DEBUG'
$script:VerboseMode = $false

# Query enhancement settings
$script:QueryIndividualDetails = $true  # Default to enhanced behavior

# List details enabled (from provider config)
$script:ListDetailsEnabled = $true

# Plan output path
$script:PlanOutput = $null

# Scratch directories for discovery (Initialize-DiscoveryDir) and for staged
# output (Publish-GeneratedFiles); the lock serialises -List runs per WorkDir.
$script:DiscoveryDir = $null
$script:DiscoveryVarFiles = @()
$script:OutputDir = $null
$script:ToolDirMarker = '.spa-manager-scratch'
$script:LockFileName = '.spa-manager.lock'
$script:PublishJournal = 'publish.json'
$script:WorkDirLock = $null

# Discovery queries attempted in this run (disabled types attempt none)
$script:QueriesAttempted = 0

# Runs one terraform command in the current directory. A scriptblock so the
# offline tests can swap in a fake and exercise the query path without terraform.
$script:QueryTerraformRunner = {
    param([string[]]$TfArgs)
    $output = & terraform @TfArgs 2>&1
    return @{ ExitCode = $LASTEXITCODE; Output = $output }
}

# =============================================================================
# HELPER FUNCTIONS - OUTPUT
# =============================================================================

function Write-Status {
    <#
    .SYNOPSIS
        Print info message with color
    #>
    param([string]$Message)
    Write-Host "[INFO] $Message" -ForegroundColor Green
}

function Write-WarningMessage {
    <#
    .SYNOPSIS
        Print warning message with color
    #>
    param([string]$Message)
    Write-Host "[WARNING] $Message" -ForegroundColor Yellow
}

function Write-ErrorMessage {
    <#
    .SYNOPSIS
        Print error message with color
    #>
    param([string]$Message)
    Write-Host "[ERROR] $Message" -ForegroundColor Red
}

function Write-SuccessMessage {
    <#
    .SYNOPSIS
        Print success message with color
    #>
    param([string]$Message)
    Write-Host "[SUCCESS] $Message" -ForegroundColor Green
}

function Write-Header {
    <#
    .SYNOPSIS
        Print section header with color
    #>
    param([string]$Message)
    Write-Host ""
    Write-Host "=== $Message ===" -ForegroundColor Blue
}

# =============================================================================
# HELPER FUNCTIONS - TEMPLATES
# =============================================================================

function Get-AuthConfig {
    <#
    .SYNOPSIS
        Get authentication configuration string
    #>
    param([bool]$HasAuthToken)
    
    if ($HasAuthToken) {
        return "auth_token = var.auth_token"
    }
    else {
        return "client_id = var.client_id`n  client_secret = var.client_secret"
    }
}

function Get-AuthVariables {
    <#
    .SYNOPSIS
        Get authentication variables string
    #>
    param([bool]$HasAuthToken)
    
    if ($HasAuthToken) {
        return $script:AUTH_TOKEN_VARIABLES
    }
    else {
        return $script:CLIENT_CREDENTIALS_VARIABLES
    }
}

function Get-RateLimitConfig {
    <#
    .SYNOPSIS
        Get rate limit configuration string
    #>
    param([bool]$HasRateLimit)
    
    if ($HasRateLimit) {
        return "rate_limit = var.rate_limit"
    }
    else {
        return ""
    }
}

function Get-RateLimitVariables {
    <#
    .SYNOPSIS
        Get rate limit variables string
    #>
    param([bool]$HasRateLimit)
    
    if ($HasRateLimit) {
        return $script:RATE_LIMIT_VARIABLES
    }
    else {
        return ""
    }
}

function Get-ListDetailsConfig {
    <#
    .SYNOPSIS
        Get list details config string
    #>
    param([bool]$Enabled)
    
    if ($Enabled) {
        return "fetch_details_on_list = var.fetch_details_on_list"
    }
    else {
        return ""
    }
}

function Get-ListDetailsVariables {
    <#
    .SYNOPSIS
        Get list details variables string
    #>
    param([bool]$Enabled)
    
    if ($Enabled) {
        return $script:LIST_DETAILS_VARIABLES
    }
    else {
        return ""
    }
}

function Format-TerraformProviderConfig {
    <#
    .SYNOPSIS
        Format complete provider configuration
    #>
    param(
        [bool]$HasAuthToken,
        [bool]$HasRateLimit,
        [bool]$ListDetails
    )
    
    $authConfig = Get-AuthConfig -HasAuthToken $HasAuthToken
    $rateLimitConfig = Get-RateLimitConfig -HasRateLimit $HasRateLimit
    $listDetailsConfig = Get-ListDetailsConfig -Enabled $ListDetails
    $authVariables = Get-AuthVariables -HasAuthToken $HasAuthToken
    $rateLimitVariables = Get-RateLimitVariables -HasRateLimit $HasRateLimit
    $listDetailsVariables = Get-ListDetailsVariables -Enabled $ListDetails
    
    return $script:TERRAFORM_PROVIDER_CONFIG -f $authConfig, $rateLimitConfig, $listDetailsConfig, $authVariables, $rateLimitVariables, $listDetailsVariables
}

function Format-DataSourceConfig {
    <#
    .SYNOPSIS
        Format data source configuration based on type
    #>
    param(
        [string]$DataSourceType,
        [hashtable]$Parameters = @{}
    )
    
    $templates = @{
        'application'              = $script:DATA_SOURCE_APPLICATION
        'access_policy'            = $script:DATA_SOURCE_ACCESS_POLICY
        'security_group'           = $script:DATA_SOURCE_SECURITY_GROUP
        'routing_domain'           = $script:DATA_SOURCE_ROUTING_DOMAIN
        'applications_all'         = $script:DATA_SOURCE_APPLICATIONS_ALL
        'access_policies_all'      = $script:DATA_SOURCE_ACCESS_POLICIES_ALL
        'security_groups_all'      = $script:DATA_SOURCE_SECURITY_GROUPS_ALL
        'routing_domains_all'      = $script:DATA_SOURCE_ROUTING_DOMAINS_ALL
        'certificates_all'         = $script:DATA_SOURCE_CERTIFICATES_ALL
        'browser_mode'             = $script:DATA_SOURCE_BROWSER_MODE
        'hybrid_config'            = $script:DATA_SOURCE_HYBRID_CONFIG
        'terminate_machine_access' = $script:DATA_SOURCE_TERMINATE_MACHINE_ACCESS
        'terminate_user_access'    = $script:DATA_SOURCE_TERMINATE_USER_ACCESS
        'session_policy'           = $script:DATA_SOURCE_SESSION_POLICY
        'session_policies_all'     = $script:DATA_SOURCE_SESSION_POLICIES_ALL
    }
    
    $template = $templates[$DataSourceType]
    if (-not $template) {
        return ''
    }
    
    # Check if template has format placeholders {0}, {1}, etc.
    # Templates without placeholders (like certificates_all, browser_mode, hybrid_config) are returned as-is
    if ($template -match '\{\d+\}') {
        # Has format placeholders - apply parameters
        switch ($DataSourceType) {
            'application' {
                return $template -f (ConvertTo-EscapedTerraformString $Parameters['item_id'])
            }
            'access_policy' {
                return $template -f (ConvertTo-EscapedTerraformString $Parameters['item_id'])
            }
            'security_group' {
                return $template -f (ConvertTo-EscapedTerraformString $Parameters['item_id'])
            }
            'routing_domain' {
                return $template -f (ConvertTo-EscapedTerraformString $Parameters['item_fqdn'])
            }
            'applications_all' {
                return $template -f $Parameters['limit_config']
            }
            'access_policies_all' {
                return $template -f $Parameters['limit_config']
            }
            'security_groups_all' {
                return $template -f $Parameters['limit_config']
            }
            'routing_domains_all' {
                return $template -f $Parameters['limit_config']
            }
            'terminate_machine_access' {
                return $template -f $Parameters['limit_config']
            }
            'terminate_user_access' {
                return $template -f $Parameters['limit_config']
            }
            'session_policy' {
                return $template -f (ConvertTo-EscapedTerraformString $Parameters['item_id'])
            }
            'session_policies_all' {
                return $template -f $Parameters['limit_config']
            }
            default {
                return $template
            }
        }
    }
    else {
        # No placeholders - return as-is
        return $template
    }
}

function Format-ResourceConfig {
    <#
    .SYNOPSIS
        Format resource configuration based on type
    #>
    param(
        [string]$ResourceType,
        [hashtable]$Parameters = @{}
    )
    
    $templates = @{
        'application'              = $script:RESOURCE_APPLICATION
        'access_policy'            = $script:RESOURCE_ACCESS_POLICY
        'security_group'           = $script:RESOURCE_SECURITY_GROUP
        'browser_mode'             = $script:RESOURCE_BROWSER_MODE
        'certificate'              = $script:RESOURCE_CERTIFICATE
        'routing_domain'           = $script:RESOURCE_ROUTING_DOMAIN
        'terminate_machine_access' = $script:RESOURCE_TERMINATE_MACHINE_ACCESS
        'terminate_user_access'    = $script:RESOURCE_TERMINATE_USER_ACCESS
    }
    
    $template = $templates[$ResourceType]
    if (-not $template) {
        return ''
    }
    
    # Apply parameters based on resource type
    switch ($ResourceType) {
        'application' {
            # {0}=safe_name, {1}=name, {2}=type, {3}=optional_fields, {4}=depends_on
            return $template -f $Parameters['safe_name'], $Parameters['name'], $Parameters['type'], $Parameters['optional_fields'], $Parameters['depends_on']
        }
        'access_policy' {
            # {0}=safe_name, {1}=name, {2}=optional_fields
            return $template -f $Parameters['safe_name'], $Parameters['name'], $Parameters['optional_fields']
        }
        'security_group' {
            # {0}=safe_name, {1}=name, {2}=app_ids, {3}=system_data_in, {4}=system_data_out, {5}=unpublished_app_data_in, {6}=unpublished_app_data_out, {7}=optional_fields
            return $template -f $Parameters['safe_name'], $Parameters['name'], $Parameters['app_ids'], $Parameters['system_data_in'], $Parameters['system_data_out'], $Parameters['unpublished_app_data_in'], $Parameters['unpublished_app_data_out'], $Parameters['optional_fields']
        }
        'browser_mode' {
            # {0}=safe_name, {1}=optional_fields
            return $template -f $Parameters['safe_name'], $Parameters['optional_fields']
        }
        'certificate' {
            # {0}=safe_name, {1}=name, {2}=certificate, {3}=optional_fields
            return $template -f $Parameters['safe_name'], $Parameters['name'], $Parameters['certificate'], $Parameters['optional_fields']
        }
        'routing_domain' {
            # {0}=safe_name, {1}=fqdn, {2}=type, {3}=optional_fields
            return $template -f $Parameters['safe_name'], $Parameters['fqdn'], $Parameters['type'], $Parameters['optional_fields']
        }
        'terminate_machine_access' {
            # {0}=safe_name, {1}=account_name, {2}=name, {3}=dns_host_name, {4}=domain_name, {5}=object_id, {6}=idp_type, {7}=duration
            return $template -f $Parameters['safe_name'], $Parameters['account_name'], $Parameters['name'], $Parameters['dns_host_name'], $Parameters['domain_name'], $Parameters['object_id'], $Parameters['idp_type'], $Parameters['duration']
        }
        'terminate_user_access' {
            # {0}=safe_name, {1}=account_name, {2}=email, {3}=domain_name, {4}=object_id, {5}=idp_type, {6}=duration
            return $template -f $Parameters['safe_name'], $Parameters['account_name'], $Parameters['email'], $Parameters['domain_name'], $Parameters['object_id'], $Parameters['idp_type'], $Parameters['duration']
        }
        default {
            return $template
        }
    }
}

# =============================================================================
# HELPER FUNCTIONS - UTILITIES
# =============================================================================

function Set-AllFeatures {
    <#
    .SYNOPSIS
        Set all feature flags to the same value
    #>
    param([bool]$Value)
    
    $script:EnableApps = $Value
    $script:EnablePolicies = $Value
    $script:EnableRoutingDomains = $Value
    $script:EnableBrowserMode = $false  # Disabled for now (matches Python)
    $script:EnableHybridConfig = $Value
    $script:EnableCertificates = $false  # Disabled for now (matches Python)
    $script:EnableSecurityGroups = $Value
    $script:EnableTerminateAccess = $Value
    $script:EnableSessionPolicies = $Value
}

function Test-Dependencies {
    <#
    .SYNOPSIS
        Check for required dependencies
    #>
    
    Write-Header "Checking Dependencies"
    
    $missingDeps = @()
    
    # Check PowerShell version
    $psVersion = $PSVersionTable.PSVersion
    if ($psVersion.Major -lt 7) {
        Write-ErrorMessage "PowerShell 7.0 or higher is required (current: $($psVersion.ToString()))"
        return $false
    }
    else {
        Write-Status "PowerShell $($psVersion.ToString()) ✓"
    }
    
    # Check for Terraform
    $terraformCmd = Get-Command terraform -ErrorAction SilentlyContinue
    if ($terraformCmd) {
        try {
            $tfVersionOutput = & terraform version 2>&1
            if ($LASTEXITCODE -eq 0) {
                $tfVersion = ($tfVersionOutput | Select-Object -First 1)
                Write-Status "$tfVersion ✓"
            }
            else {
                $missingDeps += "Terraform"
            }
        }
        catch {
            $missingDeps += "Terraform"
        }
    }
    else {
        $missingDeps += "Terraform"
    }
    
    if ($missingDeps.Count -gt 0) {
        Write-WarningMessage "Missing optional dependencies:"
        foreach ($dep in $missingDeps) {
            Write-WarningMessage "  - $dep"
        }
        Write-WarningMessage "Some features may be limited"
    }
    
    return $true
}

function Test-Credentials {
    <#
    .SYNOPSIS
        Check if credentials are configured
    #>
    
    $tfvarsPath = Join-Path $script:WorkDir "terraform.tfvars"
    
    if (-not (Test-Path $tfvarsPath)) {
        Write-WarningMessage "Credentials not found. Creating example file..."
        $examplePath = Join-Path $script:WorkDir "terraform.tfvars.example"
        if (Test-Path $examplePath) {
            Copy-Item $examplePath $tfvarsPath
        }
        Write-ErrorMessage "Please edit $tfvarsPath with your actual credentials"
        return $false
    }
    
    Write-Status "Credentials file found ✓"
    return $true
}

function Initialize-Terraform {
    <#
    .SYNOPSIS
        Initialize terraform for resource discovery
    #>
    
    Write-Header "Initializing Terraform"
    
    try {
        # Initialize terraform (assuming provider is already installed)
        Push-Location $script:WorkDir
        try {
            $result = & terraform init 2>&1
            $exitCode = $LASTEXITCODE
            
            if ($exitCode -ne 0) {
                Write-ErrorMessage "Terraform init failed: $result"
                return $false
            }
            
            Write-SuccessMessage "Terraform initialized successfully"
            return $true
        }
        finally {
            Pop-Location
        }
    }
    catch {
        Write-ErrorMessage "Failed to initialize terraform: $_"
        return $false
    }
}

function New-ProviderConfig {
    <#
    .SYNOPSIS
        Create base provider configuration
    #>
    
    Write-Header "Creating Provider Configuration"
    
    try {
        # Check authentication method
        $tfvarsPath = Join-Path $script:WorkDir "terraform.tfvars"
        $hasAuthToken = $false
        $hasClientCreds = $false
        $hasRateLimit = $false
        $listDetailsEnabled = $true  # Default to enabled
        
        if (Test-Path $tfvarsPath) {
            $lines = Get-Content $tfvarsPath
            foreach ($line in $lines) {
                $trimmedLine = $line.Trim()
                # Only check uncommented lines for authentication methods
                if ($trimmedLine -and -not $trimmedLine.StartsWith('#')) {
                    if ($trimmedLine -match 'auth_token' -and $trimmedLine -match '=') {
                        $hasAuthToken = $true
                    }
                    if ($trimmedLine -match 'client_id' -and $trimmedLine -match '=') {
                        $hasClientCreds = $true
                    }
                    if ($trimmedLine -match 'rate_limit' -and $trimmedLine -match '=') {
                        $hasRateLimit = $true
                    }
                    if ($trimmedLine -match 'fetch_details_on_list' -and $trimmedLine -match '=') {
                        $listDetailsEnabled = $trimmedLine -match 'true'
                    }
                }
            }
        }
        
        if ($hasAuthToken -and $hasClientCreds) {
            Write-ErrorMessage "Both auth_token and client_id/client_secret are configured. Please use only one authentication method."
            return $false
        }
        
        # Generate provider configuration
        $providerTfPath = Join-Path $script:WorkDir "provider.tf"
        
        if ($hasAuthToken) {
            Write-Status "Using auth_token authentication"
        }
        else {
            Write-Status "Using client credentials authentication"
        }
        
        $script:ListDetailsEnabled = $listDetailsEnabled
        if ($listDetailsEnabled) {
            $script:QueryIndividualDetails = $false  # Disable individual queries if list details are enabled
        }
        
        $providerConfig = Format-TerraformProviderConfig -HasAuthToken $hasAuthToken -HasRateLimit $hasRateLimit -ListDetails $listDetailsEnabled
        
        Set-Content -Path $providerTfPath -Value $providerConfig -Encoding UTF8
        
        # Format the file
        Push-Location $script:WorkDir
        try {
            & terraform fmt $providerTfPath 2>&1 | Out-Null
        }
        finally {
            Pop-Location
        }
        
        Write-SuccessMessage "Provider configuration created"
        return $true
    }
    catch {
        Write-ErrorMessage "Failed to create provider config: $_"
        return $false
    }
}

function Get-LimitConfig {
    <#
    .SYNOPSIS
        Generate limit parameter configuration
    #>
    
    if ($script:LimitValue -le 0) {
        return ""
    }
    return "  limit = $($script:LimitValue)"
}

function Test-IsTrue {
    <#
    .SYNOPSIS
        The one success rule for step results: exactly [bool] $true

    .DESCRIPTION
        An uncaptured call inside a step leaks into its output, so a step can
        return @($false, $true), which PowerShell reads as true. Only a single
        boolean $true counts as success.
    #>
    param($Value)
    return ($Value -is [bool]) -and $Value
}

function Get-UserDataDir {
    <#
    .SYNOPSIS
        WorkDir's terraform data directory (.terraform, or TF_DATA_DIR)
    #>
    if ($env:TF_DATA_DIR) {
        if ([System.IO.Path]::IsPathRooted($env:TF_DATA_DIR)) { return $env:TF_DATA_DIR }
        return Join-Path $script:WorkDir $env:TF_DATA_DIR
    }
    return Join-Path $script:WorkDir '.terraform'
}

function Get-VarFileArguments {
    <#
    .SYNOPSIS
        -var-file arguments for every variables file terraform would load in WorkDir

    .DESCRIPTION
        Discovery runs outside WorkDir's root, so the files terraform loads
        automatically there are passed by path (in terraform's own order)
        instead of being copied: credentials are never duplicated.
    #>
    $files = @()
    foreach ($name in @('terraform.tfvars', 'terraform.tfvars.json')) {
        $path = Join-Path $script:WorkDir $name
        if (Test-Path -LiteralPath $path -PathType Leaf) { $files += $path }
    }
    # Terraform loads *.auto.tfvars(.json), hidden ones too, matched case-sensitively, in ordinal name order
    [string[]]$auto = @(Get-ChildItem -LiteralPath $script:WorkDir -File -Force -ErrorAction SilentlyContinue |
        Where-Object { $_.Name.EndsWith('.auto.tfvars', [System.StringComparison]::Ordinal) -or
            $_.Name.EndsWith('.auto.tfvars.json', [System.StringComparison]::Ordinal) } |
        ForEach-Object { $_.Name })
    [System.Array]::Sort($auto, [System.StringComparer]::Ordinal)
    $files += @($auto | ForEach-Object { Join-Path $script:WorkDir $_ })
    return @($files | ForEach-Object { "-var-file=$_" })
}

function New-ToolScratchDir {
    <#
    .SYNOPSIS
        Create a uniquely named, marked scratch directory inside WorkDir

    .DESCRIPTION
        Terraform never loads subdirectories of its root module, so nothing in
        here is seen by plans in WorkDir. The marker lets Remove-StaleToolDirs
        delete only directories this tool created.
    #>
    param([string]$Kind)
    $dir = Join-Path $script:WorkDir ".spa-$Kind-$([guid]::NewGuid().ToString('N'))"
    New-Item -ItemType Directory -Path $dir -ErrorAction Stop | Out-Null
    Set-Content -LiteralPath (Join-Path $dir $script:ToolDirMarker) -Value 'created by spa_manager.ps1; safe to delete' -Encoding UTF8
    return $dir
}

function Remove-ToolScratchDir {
    param([string]$Path)
    if ($Path -and (Test-Path -LiteralPath (Join-Path $Path $script:ToolDirMarker) -PathType Leaf)) {
        Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Enter-WorkDirLock {
    <#
    .SYNOPSIS
        Take the WorkDir lock that serialises -List / -Clean ($false if it cannot be taken)

    .DESCRIPTION
        An exclusive handle on .spa-manager.lock, released by Exit-WorkDirLock
        or by the OS when the process dies, so a killed run never leaves a
        stale lock. While it is held, no other run uses a scratch directory.
    #>
    $path = Join-Path $script:WorkDir $script:LockFileName
    try {
        $script:WorkDirLock = [System.IO.File]::Open($path, 'OpenOrCreate', 'ReadWrite', 'None')
        return $true
    }
    catch {
        Write-ErrorMessage "Could not lock $($script:WorkDir) ($path): $($_.Exception.GetBaseException().Message). If another spa_manager.ps1 run is using it, wait for it to finish"
        return $false
    }
}

function Invoke-WithWorkDirLock {
    <#
    .SYNOPSIS
        Run -Plan / -Apply / -Update / -Validate holding the WorkDir lock ($false if busy or half-published)

    .DESCRIPTION
        Without the lock, a -Plan during a -List could write a tfplan for the
        old files after -List deleted it, or read files while they are swapped.
    #>
    param([scriptblock]$Action)
    if (-not (Enter-WorkDirLock)) { return $false }
    try {
        if (-not (Test-NoInterruptedPublish)) { return $false }
        return (& $Action)
    }
    finally { Exit-WorkDirLock }
}

function Exit-WorkDirLock {
    if ($script:WorkDirLock) {
        $script:WorkDirLock.Dispose()
        $script:WorkDirLock = $null
    }
}

function Remove-StaleToolDirs {
    <#
    .SYNOPSIS
        Remove scratch directories a killed run left behind (only marked ones)

    .DESCRIPTION
        Call only while holding the WorkDir lock: then no marked directory can
        belong to a live run.
    #>
    Get-ChildItem -LiteralPath $script:WorkDir -Directory -Force -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match '^\.spa-(discovery|output)-[0-9a-f]{32}$' } |
        ForEach-Object { Remove-ToolScratchDir -Path $_.FullName }
}

function Invoke-InDiscoveryDir {
    <#
    .SYNOPSIS
        Run one terraform command in the discovery directory, with its own data
        directory and the default workspace
    #>
    param([string[]]$TfArgs)
    $names = @('TF_DATA_DIR', 'TF_WORKSPACE', 'TF_CLI_CONFIG_FILE', 'TF_PLUGIN_CACHE_DIR')
    $saved = @{}
    foreach ($name in $names) { $saved[$name] = [Environment]::GetEnvironmentVariable($name) }
    Push-Location -LiteralPath $script:DiscoveryDir
    try {
        # Relative CLI config / plugin cache paths mean WorkDir, as for -Plan / -Apply
        foreach ($name in @('TF_CLI_CONFIG_FILE', 'TF_PLUGIN_CACHE_DIR')) {
            $value = $saved[$name]
            if ($value -and -not [System.IO.Path]::IsPathRooted($value)) {
                [Environment]::SetEnvironmentVariable($name, (Join-Path $script:WorkDir $value))
            }
        }
        $env:TF_DATA_DIR = Join-Path $script:DiscoveryDir '.terraform'
        $env:TF_WORKSPACE = $null
        return & $script:QueryTerraformRunner $TfArgs
    }
    finally {
        foreach ($name in $names) { [Environment]::SetEnvironmentVariable($name, $saved[$name]) }
        Pop-Location
    }
}

function Initialize-DiscoveryDir {
    <#
    .SYNOPSIS
        Create and initialise the scratch root module discovery queries run in

    .DESCRIPTION
        Holds a copy of provider.tf (and the lock file) plus one query at a
        time, with its own data directory and local state. WorkDir's other .tf
        files, its state, workspace and backend are never involved, so a
        leftover or broken spa_resources.tf / imports.tf, a selected workspace
        or a remote backend cannot change what a query reads. The provider
        WorkDir's init installed is reused (-plugin-dir), so nothing is
        downloaded again.
    #>
    $providerTf = Join-Path $script:WorkDir 'provider.tf'
    if (-not (Test-Path -LiteralPath $providerTf -PathType Leaf)) {
        Write-ErrorMessage "provider.tf not found in $($script:WorkDir); run -Setup or -List"
        return $false
    }
    try {
        $script:DiscoveryVarFiles = @(Get-VarFileArguments)
        $script:DiscoveryDir = New-ToolScratchDir -Kind 'discovery'
        Copy-Item -LiteralPath $providerTf -Destination $script:DiscoveryDir -ErrorAction Stop
        $lock = Join-Path $script:WorkDir '.terraform.lock.hcl'
        if (Test-Path -LiteralPath $lock -PathType Leaf) {
            Copy-Item -LiteralPath $lock -Destination $script:DiscoveryDir -ErrorAction Stop
        }
        $initArgs = @('init', '-input=false', '-no-color')
        $providers = Join-Path (Get-UserDataDir) 'providers'
        if (Test-Path -LiteralPath $providers -PathType Container) {
            $initArgs += "-plugin-dir=$providers"
        }
        $run = Invoke-InDiscoveryDir -TfArgs $initArgs
        if ($run.ExitCode -ne 0) {
            Write-ErrorMessage "Terraform init for discovery failed: $($run.Output)"
            Remove-DiscoveryDir
            return $false
        }
        return $true
    }
    catch {
        Write-ErrorMessage "Could not prepare the discovery directory: $_"
        Remove-DiscoveryDir
        return $false
    }
}

function Remove-DiscoveryDir {
    Remove-ToolScratchDir -Path $script:DiscoveryDir
    $script:DiscoveryDir = $null
    $script:DiscoveryVarFiles = @()
}

function Invoke-DiscoveryQuery {
    <#
    .SYNOPSIS
        Apply one query config in the discovery directory and return its output

    .DESCRIPTION
        The value is read from the output the config itself declares, never by
        guessing among whatever outputs exist, and the scratch state is
        cleared before each query, so one query can never return another's data.

    .OUTPUTS
        @{ Ok = $true; Value = <output value> } or @{ Ok = $false; Error = <message> }
    #>
    param(
        [string]$ConfigContent,
        [string]$LogName
    )

    $outputMatch = [regex]::Match($ConfigContent, 'output\s+"([^"]+)"')
    if (-not $outputMatch.Success) {
        return @{ Ok = $false; Error = 'query config declares no output' }
    }
    $outputName = $outputMatch.Groups[1].Value
    if (-not $script:DiscoveryDir) {
        return @{ Ok = $false; Error = 'discovery directory not initialised' }
    }

    $queryTf = Join-Path $script:DiscoveryDir 'query.tf'
    $stateFiles = @('terraform.tfstate', 'terraform.tfstate.backup') | ForEach-Object { Join-Path $script:DiscoveryDir $_ }
    try {
        foreach ($path in $stateFiles) { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue }
        Set-Content -LiteralPath $queryTf -Value $ConfigContent -Encoding UTF8 -ErrorAction Stop

        if ($script:DebugMode) {
            $env:TF_LOG_PROVIDER = $script:DebugLevel
            $env:TF_LOG_PATH = Join-Path $script:WorkDir $LogName
        }

        $apply = Invoke-InDiscoveryDir -TfArgs (@('apply', '-auto-approve', '-input=false', '-no-color') + $script:DiscoveryVarFiles)
        if ($apply.ExitCode -ne 0) {
            return @{ Ok = $false; Error = "terraform apply failed: $($apply.Output)" }
        }
        $output = Invoke-InDiscoveryDir -TfArgs @('output', '-json', '-no-color')
        if ($output.ExitCode -ne 0) {
            return @{ Ok = $false; Error = "terraform output failed: $($output.Output)" }
        }
        try {
            $outputs = ($output.Output -join "`n") | ConvertFrom-Json -Depth 100 -ErrorAction Stop
        }
        catch {
            return @{ Ok = $false; Error = "could not parse terraform output JSON: $_" }
        }
        if ($null -eq $outputs -or -not ($outputs.PSObject.Properties.Name -contains $outputName)) {
            return @{ Ok = $false; Error = "terraform output has no '$outputName'" }
        }
        return @{ Ok = $true; Value = $outputs.$outputName.value }
    }
    catch {
        return @{ Ok = $false; Error = "$_" }
    }
    finally {
        foreach ($path in @($queryTf) + $stateFiles) { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue }
    }
}

function Remove-FileVerified {
    <#
    .SYNOPSIS
        Delete one file and confirm it is gone ($false, with an error, if not)
    #>
    param([string]$Path)
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) {
        return $true
    }
    try {
        Remove-Item -LiteralPath $Path -Force -ErrorAction Stop
    }
    catch {
        Write-ErrorMessage "Could not delete ${Path}: $_"
    }
    if (Test-Path -LiteralPath $Path) {
        Write-ErrorMessage "$Path still exists; delete it and re-run -List"
        return $false
    }
    return $true
}

function Get-ActiveStateTarget {
    <#
    .SYNOPSIS
        Where WorkDir's active state lives: a local file, or a non-local backend

    .DESCRIPTION
        Follows terraform: TF_WORKSPACE, else the workspace 'terraform workspace
        select' recorded, else default; the backend recorded by init (a local
        backend's path / workspace_dir are honoured).

    .OUTPUTS
        @{ Remote = $false; Path; Workspace } or @{ Remote = $true; Backend }
    #>
    $dataDir = Get-UserDataDir
    $backendType = 'local'
    $config = $null
    $backendFile = Join-Path $dataDir 'terraform.tfstate'
    if (Test-Path -LiteralPath $backendFile -PathType Leaf) {
        try {
            $backend = Get-Content -LiteralPath $backendFile -Raw | ConvertFrom-Json -ErrorAction Stop
            if ($backend.backend.type) {
                $backendType = $backend.backend.type
                $config = $backend.backend.config
            }
        }
        catch {
            $backendType = 'unknown'
        }
    }
    if ($backendType -ne 'local') {
        return @{ Remote = $true; Backend = $backendType }
    }

    $workspace = 'default'
    $environmentFile = Join-Path $dataDir 'environment'
    if ($env:TF_WORKSPACE) {
        $workspace = $env:TF_WORKSPACE
    }
    elseif (Test-Path -LiteralPath $environmentFile -PathType Leaf) {
        $selected = (Get-Content -LiteralPath $environmentFile -Raw).Trim()
        if ($selected) { $workspace = $selected }
    }

    $resolve = { param($p) if ([System.IO.Path]::IsPathRooted($p)) { $p } else { Join-Path $script:WorkDir $p } }
    # Workspace names are case-sensitive: 'Default' is not the default workspace
    if ($workspace -ceq 'default') {
        $path = if ($config -and $config.path) { & $resolve $config.path } else { Join-Path $script:WorkDir 'terraform.tfstate' }
    }
    else {
        $wsDir = if ($config -and $config.workspace_dir) { & $resolve $config.workspace_dir } else { Join-Path $script:WorkDir 'terraform.tfstate.d' }
        $path = Join-Path (Join-Path $wsDir $workspace) 'terraform.tfstate'
    }
    return @{ Remote = $false; Path = $path; Workspace = $workspace }
}

function Get-GeneratedFilePath {
    <#
    .SYNOPSIS
        Path a generated file is written to (staging directory during -List)
    #>
    param([string]$Name)
    $dir = if ($script:OutputDir) { $script:OutputDir } else { $script:WorkDir }
    return Join-Path $dir $Name
}

function Publish-GeneratedFiles {
    <#
    .SYNOPSIS
        Replace spa_resources.tf / imports.tf and drop the active state, all or nothing

    .DESCRIPTION
        migrate.ps1 runs -List then -Apply in one directory for two tenants, so
        state describing the previous export must not outlive it. Only the
        active workspace's state goes; other workspaces, backups and copies
        stay. A non-local backend's state cannot be reset here: warn.

        The planned moves are journalled and the directory unmarked before the
        first move, so a failure, or a run killed half-way, is rolled back
        (Restore-PublishJournal): WorkDir ends with either the complete new
        output and no state, or exactly what it had before.

    .OUTPUTS
        @{ Ok = $true } or @{ Ok = $false; Restored = <bool> }
    #>
    param([string]$From)
    $state = Get-ActiveStateTarget
    $entries = @()
    if ($state.Remote) {
        Write-WarningMessage "WorkDir uses the '$($state.Backend)' backend; its state was NOT reset. If it describes another tenant or an older export, the next plan will show destroys"
    }
    else {
        $entries += [ordered]@{ Path = $state.Path; Backup = 'previous.tfstate'; Source = $null }
    }
    foreach ($name in @('spa_resources.tf', 'imports.tf')) {
        $entries += [ordered]@{ Path = (Join-Path $script:WorkDir $name); Backup = "previous-$name"; Source = $name }
    }
    foreach ($entry in $entries) { $entry.HadOriginal = [bool](Test-Path -LiteralPath $entry.Path) }

    try {
        ConvertTo-Json -InputObject @($entries) -Depth 5 | Set-Content -LiteralPath (Join-Path $From $script:PublishJournal) -Encoding UTF8 -ErrorAction Stop
        Remove-Item -LiteralPath (Join-Path $From $script:ToolDirMarker) -Force -ErrorAction Stop
    }
    catch {
        Write-ErrorMessage "Could not prepare publishing: $($_.Exception.Message)"
        return @{ Ok = $false; Restored = $true }
    }

    try {
        foreach ($entry in $entries) {
            if ($entry.HadOriginal) { [System.IO.File]::Move($entry.Path, (Join-Path $From $entry.Backup)) }
            if ($entry.Source) { [System.IO.File]::Move((Join-Path $From $entry.Source), $entry.Path) }
        }
    }
    catch {
        Write-ErrorMessage "Could not replace the generated files or the state: $($_.Exception.Message)"
        return @{ Ok = $false; Restored = (Restore-PublishJournal -Dir $From) }
    }
    # Committed: retire the journal before anything else, so no later failure or
    # interrupted cleanup can make this directory look like a pending rollback
    if (-not (Complete-PublishJournal -Dir $From)) {
        return @{ Ok = $false; Restored = (Restore-PublishJournal -Dir $From) }
    }
    return @{ Ok = $true }
}

function Complete-PublishJournal {
    <#
    .SYNOPSIS
        Close a publish (committed or rolled back): delete its journal, then mark the directory disposable
    #>
    param([string]$Dir)
    try {
        Remove-Item -LiteralPath (Join-Path $Dir $script:PublishJournal) -Force -ErrorAction Stop
    }
    catch {
        Write-ErrorMessage "Could not remove the publish journal in ${Dir}: $($_.Exception.Message)"
        return $false
    }
    Set-Content -LiteralPath (Join-Path $Dir $script:ToolDirMarker) -Value 'created by spa_manager.ps1; safe to delete' -Encoding UTF8 -ErrorAction SilentlyContinue
    return $true
}

function Restore-PublishJournal {
    <#
    .SYNOPSIS
        Roll back a failed or interrupted publish from its journal ($false if anything could not be)

    .DESCRIPTION
        Newest first: a moved-aside original is copied back over whatever
        replaced it; a new file placed where nothing existed is removed. Copies
        keep the previous* files until the journal is gone, so an interrupted
        or partly failed rollback can simply be run again. Once all of it is
        back, the journal is deleted and the directory marked disposable.
    #>
    param([string]$Dir)
    try {
        $entries = @(Get-Content -LiteralPath (Join-Path $Dir $script:PublishJournal) -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop)
    }
    catch {
        Write-ErrorMessage "Could not read the publish journal in ${Dir}: $_"
        return $false
    }
    $ok = $true
    for ($i = $entries.Count - 1; $i -ge 0; $i--) {
        $entry = $entries[$i]
        try {
            $backup = Join-Path $Dir $entry.Backup
            if ($entry.HadOriginal) {
                if (Test-Path -LiteralPath $backup -PathType Leaf) {
                    # Already back (a re-run, or a move that copied but could not delete): leave it
                    if (-not (Test-SameFileContent -Path $entry.Path -Other $backup)) { [System.IO.File]::Copy($backup, $entry.Path, $true) }
                }
                elseif (-not (Test-Path -LiteralPath $entry.Path) -or
                    ($entry.Source -and -not (Test-Path -LiteralPath (Join-Path $Dir $entry.Source)))) {
                    # The original was moved aside, but its copy is gone
                    Write-ErrorMessage "The previous copy of $($entry.Path) ($($entry.Backup)) is missing"
                    $ok = $false
                }
            }
            elseif ($entry.Source -and -not (Test-Path -LiteralPath (Join-Path $Dir $entry.Source)) -and (Test-Path -LiteralPath $entry.Path -PathType Leaf)) {
                [System.IO.File]::Delete($entry.Path)
            }
        }
        catch {
            Write-ErrorMessage "Could not restore $($entry.Path): $($_.Exception.Message)"
            $ok = $false
        }
    }
    if ($ok) { $ok = Complete-PublishJournal -Dir $Dir }
    return $ok
}

function Test-SameFileContent {
    param([string]$Path, [string]$Other)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }
    try {
        $a = [System.IO.File]::ReadAllBytes($Path)
        $b = [System.IO.File]::ReadAllBytes($Other)
        return [System.Linq.Enumerable]::SequenceEqual($a, $b)
    }
    catch { return $false }
}

function Get-InterruptedPublishDirs {
    <#
    .SYNOPSIS
        Output directories whose publish neither committed nor rolled back (journal, no marker)
    #>
    return @(Get-ChildItem -LiteralPath $script:WorkDir -Directory -Force -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match '^\.spa-output-[0-9a-f]{32}$' -and
            (Test-Path -LiteralPath (Join-Path $_.FullName $script:PublishJournal) -PathType Leaf) -and
            -not (Test-Path -LiteralPath (Join-Path $_.FullName $script:ToolDirMarker)) } |
        ForEach-Object { $_.FullName })
}

function Restore-InterruptedPublish {
    <#
    .SYNOPSIS
        Roll back what a killed -List left half-published (call while holding the WorkDir lock)
    #>
    foreach ($dir in Get-InterruptedPublishDirs) {
        Write-WarningMessage "A previous -List was interrupted while replacing spa_resources.tf / imports.tf / state; restoring them from $dir"
        if (-not (Restore-PublishJournal -Dir $dir)) {
            Write-ErrorMessage "Could not restore everything; the previous files and state (previous*) are kept in $dir"
            return $false
        }
        Remove-ToolScratchDir -Path $dir
    }
    return $true
}

function Test-NoInterruptedPublish {
    <#
    .SYNOPSIS
        $false (with an error) while a half-published -List output is in WorkDir
    #>
    $dirs = @(Get-InterruptedPublishDirs)
    if ($dirs.Count -gt 0) {
        Write-ErrorMessage "A -List was interrupted while replacing spa_resources.tf / imports.tf / state ($($dirs -join ', ')); run -List again to restore or regenerate them"
        return $false
    }
    return $true
}

function Invoke-TerraformQuery {
    <#
    .SYNOPSIS
        Run one list query and store its output in memory under $DataKey

    .OUTPUTS
        $true only when the query's own output was read and parsed
    #>
    param(
        [string]$ConfigContent,
        [string]$DataKey
    )

    $script:QueriesAttempted++
    $result = Invoke-DiscoveryQuery -ConfigContent $ConfigContent -LogName 'debug-terraform.log'
    if (-not $result.Ok) {
        Write-WarningMessage "Discovery query for $DataKey failed: $($result.Error)"
        return $false
    }

    $finalData = @{
        timestamp = (Get-Date).ToString('o')
        source = 'terraform_query'
    }
    $extractedData = $result.Value
    if ($extractedData -is [PSCustomObject]) {
        $extractedData.PSObject.Properties | ForEach-Object { $finalData[$_.Name] = $_.Value }
    }
    elseif ($extractedData -is [hashtable]) {
        foreach ($key in $extractedData.Keys) { $finalData[$key] = $extractedData[$key] }
    }
    $script:ResourceData[$DataKey] = $finalData

    if ($script:DebugMode) {
        Write-Status "Stored data for $DataKey in memory"
    }
    return $true
}

function Get-IndividualItem {
    <#
    .SYNOPSIS
        Query individual item details using single-item data sources
    #>
    param(
        [string]$ItemType,
        [string]$ItemId,
        [string]$ItemName = $null
    )

    $config = switch ($ItemType) {
        'application' { Format-DataSourceConfig -DataSourceType 'application' -Parameters @{ item_id = $ItemId } }
        'access_policy' { Format-DataSourceConfig -DataSourceType 'access_policy' -Parameters @{ item_id = $ItemId } }
        'security_group' { Format-DataSourceConfig -DataSourceType 'security_group' -Parameters @{ item_id = $ItemId } }
        # Routing domains are looked up by fqdn
        'routing_domain' { Format-DataSourceConfig -DataSourceType 'routing_domain' -Parameters @{ item_fqdn = $(if ($ItemName) { $ItemName } else { $ItemId }) } }
        'session_policy' { Format-DataSourceConfig -DataSourceType 'session_policy' -Parameters @{ item_id = $ItemId } }
        default { $null }
    }
    if (-not $config) {
        if ($script:DebugMode) {
            Write-WarningMessage "Individual query not supported for item type: $ItemType"
        }
        return $null
    }

    $result = Invoke-DiscoveryQuery -ConfigContent $config -LogName "debug-terraform-individual-$ItemType.log"
    if (-not $result.Ok) {
        if ($script:DebugMode) {
            Write-WarningMessage "Individual query for $ItemType '$($ItemName ?? $ItemId)' (ID: $ItemId) failed: $($result.Error)"
        }
        return $null
    }
    if ($script:DebugMode) {
        Write-Status "Successfully queried individual $ItemType`: $ItemId"
    }
    return $result.Value
}

function Update-ResourceDataWithIndividualQueries {
    <#
    .SYNOPSIS
        Enhance list data by querying individual items for complete details
    #>
    param([string]$DataKey)
    
    if (-not $script:QueryIndividualDetails) {
        return $true  # Skip enhancement if disabled
    }
    
    $data = $script:ResourceData[$DataKey]
    if (-not $data -or $data.ContainsKey('error')) {
        return $true  # Nothing to enhance
    }
    
    $listKey = $script:ListKeyMapping[$DataKey]
    if (-not $listKey -or -not $data.ContainsKey($listKey)) {
        return $true  # No list to enhance
    }
    
    $itemType = $script:ListTypeMapping[$DataKey]
    if (-not $itemType) {
        return $false
    }
    
    $itemsList = $data[$listKey]
    if (-not ($itemsList -is [array]) -or $itemsList.Count -eq 0) {
        return $true  # Nothing to enhance
    }
    
    $enhancedItems = @()
    $totalItems = $itemsList.Count
    
    Write-Status "Enhancing $DataKey data by querying $totalItems individual items..."
    
    for ($i = 0; $i -lt $itemsList.Count; $i++) {
        $item = $itemsList[$i]
        
        if (-not ($item -is [PSCustomObject]) -and -not ($item -is [hashtable])) {
            $enhancedItems += $item
            continue
        }
        
        # Get item properties (handle both PSCustomObject and hashtable)
        $itemId = $null
        $itemName = $null
        
        if ($item -is [PSCustomObject]) {
            $itemId = $item.id
            $itemName = $item.name
        }
        else {
            $itemId = $item['id']
            $itemName = $item['name']
        }
        
        # Special handling for routing domains - use fqdn as the identifier
        if ($itemType -eq 'routing_domain') {
            if ($item -is [PSCustomObject]) {
                $itemName = if ($item.fqdn) { $item.fqdn } else { $itemName }
                if (-not $itemId) { $itemId = $item.fqdn }
            }
            else {
                $itemName = if ($item['fqdn']) { $item['fqdn'] } else { $itemName }
                if (-not $itemId) { $itemId = $item['fqdn'] }
            }
        }
        
        if (-not $itemId) {
            if ($script:DebugMode) {
                Write-WarningMessage "No ID found for $itemType item"
            }
            $enhancedItems += $item
            continue
        }
        
        if ($script:VerboseMode) {
            Write-Status "  Querying $itemType $($i+1)/$totalItems`: $($itemName ?? $itemId)"
        }
        
        # Query individual item details
        $detailedItem = Get-IndividualItem -ItemType $itemType -ItemId $itemId -ItemName $itemName
        
        if ($detailedItem) {
            # Use the detailed data instead of the list data
            $enhancedItems += $detailedItem
            if ($script:DebugMode) {
                Write-Status "  Enhanced $itemType`: $($itemName ?? $itemId)"
            }
        }
        else {
            # Fall back to original item if individual query failed
            $enhancedItems += $item
            if ($script:DebugMode) {
                Write-WarningMessage "  Failed to enhance $itemType`: $($itemName ?? $itemId), using list data"
            }
        }
    }
    
    # Update the data with enhanced items
    $data[$listKey] = $enhancedItems
    $script:ResourceData[$DataKey] = $data
    
    Write-SuccessMessage "Enhanced $DataKey data with individual queries ($($enhancedItems.Count) items)"
    return $true
}

# =============================================================================
# RESOURCE LISTING FUNCTIONS
# =============================================================================

function Get-Applications {
    <#
    .SYNOPSIS
        List applications and generate JSON data
    #>
    if (-not $script:EnableApps) {
        return $true
    }
    
    Write-Header "Listing Applications"
    
    $limitConfig = Get-LimitConfig
    $config = Format-DataSourceConfig -DataSourceType 'applications_all' -Parameters @{ limit_config = $limitConfig }
    
    $success = Invoke-TerraformQuery -ConfigContent $config -DataKey 'applications'
    
    if ($success -and $script:QueryIndividualDetails -and $script:DetailsForApps) {
        # Enhance with individual queries
        $null = Update-ResourceDataWithIndividualQueries -DataKey 'applications'
    }
    
    return $success
}

function Get-AccessPolicies {
    <#
    .SYNOPSIS
        List access policies and generate JSON data
    #>
    if (-not $script:EnablePolicies) {
        return $true
    }
    
    Write-Header "Listing Access Policies"
    
    $limitConfig = Get-LimitConfig
    $config = Format-DataSourceConfig -DataSourceType 'access_policies_all' -Parameters @{ limit_config = $limitConfig }
    
    $success = Invoke-TerraformQuery -ConfigContent $config -DataKey 'access_policies'
    
    if ($success -and $script:QueryIndividualDetails -and $script:DetailsForPolicies) {
        # Enhance with individual queries
        $null = Update-ResourceDataWithIndividualQueries -DataKey 'access_policies'
    }
    
    return $success
}

function Get-SessionPolicies {
    <#
    .SYNOPSIS
        List session policies and generate JSON data
    #>
    if (-not $script:EnableSessionPolicies) {
        return $true
    }
    
    Write-Header "Listing Session Policies"
    
    $limitConfig = Get-LimitConfig
    $config = Format-DataSourceConfig -DataSourceType 'session_policies_all' -Parameters @{ limit_config = $limitConfig }
    
    $success = Invoke-TerraformQuery -ConfigContent $config -DataKey 'session_policies'
    
    if ($success -and $script:QueryIndividualDetails -and $script:DetailsForSessionPolicies) {
        # Enhance with individual queries to get full rule/condition detail
        $null = Update-ResourceDataWithIndividualQueries -DataKey 'session_policies'
    }
    
    return $success
}

function Get-SecurityGroups {
    <#
    .SYNOPSIS
        List security groups and generate JSON data
    #>
    if (-not $script:EnableSecurityGroups) {
        return $true
    }
    
    Write-Header "Listing Security Groups"
    
    $limitConfig = Get-LimitConfig
    $config = Format-DataSourceConfig -DataSourceType 'security_groups_all' -Parameters @{ limit_config = $limitConfig }
    
    $success = Invoke-TerraformQuery -ConfigContent $config -DataKey 'security_groups'
    
    if ($success -and $script:QueryIndividualDetails -and $script:DetailsForSecurityGroups) {
        # Enhance with individual queries
        $null = Update-ResourceDataWithIndividualQueries -DataKey 'security_groups'
    }
    
    return $success
}

function Get-RoutingDomains {
    <#
    .SYNOPSIS
        List routing domains and generate JSON data
    #>
    if (-not $script:EnableRoutingDomains) {
        return $true
    }
    
    Write-Header "Listing Routing Domains"
    
    $limitConfig = Get-LimitConfig
    $config = Format-DataSourceConfig -DataSourceType 'routing_domains_all' -Parameters @{ limit_config = $limitConfig }
    
    $success = Invoke-TerraformQuery -ConfigContent $config -DataKey 'routing_domains'
    
    if ($success -and $script:QueryIndividualDetails -and $script:DetailsForRoutingDomains) {
        # Enhance with individual queries
        $null = Update-ResourceDataWithIndividualQueries -DataKey 'routing_domains'
    }
    
    return $success
}

function Get-Certificates {
    <#
    .SYNOPSIS
        List certificates and generate JSON data
    #>
    if (-not $script:EnableCertificates) {
        return $true
    }
    
    Write-Header "Listing Certificates"
    
    $config = Format-DataSourceConfig -DataSourceType 'certificates_all'
    
    return Invoke-TerraformQuery -ConfigContent $config -DataKey 'certificates'
}

function Get-BrowserMode {
    <#
    .SYNOPSIS
        Get browser mode configuration
    #>
    if (-not $script:EnableBrowserMode) {
        return $true
    }
    
    Write-Header "Getting Browser Mode Configuration"
    
    $config = Format-DataSourceConfig -DataSourceType 'browser_mode'
    
    return Invoke-TerraformQuery -ConfigContent $config -DataKey 'browser_mode'
}

function Get-HybridConfig {
    <#
    .SYNOPSIS
        Get hybrid configuration
    #>
    if (-not $script:EnableHybridConfig) {
        return $true
    }
    
    Write-Header "Getting Hybrid Configuration"
    
    $config = Format-DataSourceConfig -DataSourceType 'hybrid_config'
    
    return Invoke-TerraformQuery -ConfigContent $config -DataKey 'hybrid_config'
}

function Get-TerminateMachineAccess {
    <#
    .SYNOPSIS
        List terminate machine access resources
    #>
    if (-not $script:EnableTerminateAccess) {
        return $true
    }
    
    Write-Header "Listing Terminate Machine Access"
    
    $limitConfig = Get-LimitConfig
    $config = Format-DataSourceConfig -DataSourceType 'terminate_machine_access' -Parameters @{ limit_config = $limitConfig }
    
    return Invoke-TerraformQuery -ConfigContent $config -DataKey 'terminate_machine_access'
}

function Get-TerminateUserAccess {
    <#
    .SYNOPSIS
        List terminate user access resources
    #>
    if (-not $script:EnableTerminateAccess) {
        return $true
    }
    
    Write-Header "Listing Terminate User Access"
    
    $limitConfig = Get-LimitConfig
    $config = Format-DataSourceConfig -DataSourceType 'terminate_user_access' -Parameters @{ limit_config = $limitConfig }
    
    return Invoke-TerraformQuery -ConfigContent $config -DataKey 'terminate_user_access'
}

function Save-TerraformEnv {
    <#
    .SYNOPSIS
        Save and clear environment variables that can corrupt terraform invocations.
    .DESCRIPTION
        TF_LOG, TF_LOG_CORE  - cause timestamped log lines to bleed into captured stderr,
                               corrupting 'terraform output -json' parsing.
        TF_CLI_ARGS_output   - can change output format away from JSON (e.g. -raw).
        TF_CLI_ARGS          - injects flags into every subcommand, including ones that
                               don't support those flags (e.g. -json injected into fmt).
        Returns a hashtable that must be passed to Restore-TerraformEnv when done.
    #>
    $saved = @{
        TF_LOG             = $env:TF_LOG
        TF_LOG_CORE        = $env:TF_LOG_CORE
        TF_CLI_ARGS_output = $env:TF_CLI_ARGS_output
        TF_CLI_ARGS        = $env:TF_CLI_ARGS
    }
    $env:TF_LOG             = $null
    $env:TF_LOG_CORE        = $null
    $env:TF_CLI_ARGS_output = $null
    $env:TF_CLI_ARGS        = $null
    return $saved
}

function Restore-TerraformEnv {
    <#
    .SYNOPSIS
        Restore environment variables previously saved by Save-TerraformEnv.
    #>
    param([hashtable]$Saved)
    $env:TF_LOG             = $Saved['TF_LOG']
    $env:TF_LOG_CORE        = $Saved['TF_LOG_CORE']
    $env:TF_CLI_ARGS_output = $Saved['TF_CLI_ARGS_output']
    $env:TF_CLI_ARGS        = $Saved['TF_CLI_ARGS']
}

function Find-Resources {
    <#
    .SYNOPSIS
        Main resource discovery function

    .DESCRIPTION
        Every enabled resource type must be read. One failed query fails the
        whole discovery: generating from partial data would silently drop that
        type from spa_resources.tf / imports.tf and still report success.
    #>
    Write-Header "Discovering SPA Resources"

    $discoverySteps = [ordered]@{
        'applications'             = { Get-Applications }
        'access policies'          = { Get-AccessPolicies }
        'session policies'         = { Get-SessionPolicies }
        'security groups'          = { Get-SecurityGroups }
        'routing domains'          = { Get-RoutingDomains }
        'certificates'             = { Get-Certificates }
        'browser mode'             = { Get-BrowserMode }
        'hybrid config'            = { Get-HybridConfig }
        'terminate machine access' = { Get-TerminateMachineAccess }
        'terminate user access'    = { Get-TerminateUserAccess }
    }

    $script:QueriesAttempted = 0
    if (-not (Initialize-DiscoveryDir)) {
        return $false
    }
    $failed = @()
    try {
        foreach ($name in $discoverySteps.Keys) {
            try {
                $result = & $discoverySteps[$name]
            }
            catch {
                Write-WarningMessage "Error discovering ${name}: $_"
                $result = $false
            }
            if (-not (Test-IsTrue $result)) {
                $failed += $name
            }
        }
    }
    finally {
        Remove-DiscoveryDir
    }

    if ($failed.Count -gt 0) {
        Write-ErrorMessage "Discovery failed for: $($failed -join ', ') (see warnings above)"
        return $false
    }
    if ($script:QueriesAttempted -eq 0) {
        Write-ErrorMessage "No discovery query ran: no resource type is enabled (check -Enable)"
        return $false
    }
    Write-Status "Completed all $($script:QueriesAttempted) discovery queries"
    return $true
}

# =============================================================================
# RESOURCE GENERATION HELPER FUNCTIONS
# =============================================================================

function Get-DomainFromUrl {
    <#
    .SYNOPSIS
        Extract domain from a URL string
    .EXAMPLE
        Get-DomainFromUrl "https://testapp.com" # Returns: testapp.com
    #>
    param([string]$Url)
    
    if (-not $Url) {
        return ""
    }
    
    # If it's already just a domain pattern (with or without wildcard), return as-is
    if (-not $Url.StartsWith('http://') -and -not $Url.StartsWith('https://')) {
        return $Url
    }
    
    # Parse URL to extract domain
    try {
        $uri = [System.Uri]::new($Url)
        $netloc = $uri.Host
        return $netloc
    }
    catch {
        # Fallback: simple string manipulation
        $url = $Url -replace '^https?://', ''
        $domainWithPort = ($url -split '/')[0]
        # Strip port if present
        if ($domainWithPort -match ':') {
            $domainWithPort = ($domainWithPort -split ':')[0]
        }
        return $domainWithPort
    }
}

function Get-DestinationsFromApp {
    <#
    .SYNOPSIS
        Extract destination values from application's destination field
    #>
    param([object]$App)
    
    $destinations = @()
    
    # Get destination list from app (handle both PSCustomObject and hashtable)
    $destinationList = $null
    if ($App -is [PSCustomObject]) {
        $destinationList = $App.destination
    }
    elseif ($App -is [hashtable]) {
        $destinationList = $App['destination']
    }
    
    if ($destinationList -is [array]) {
        foreach ($destItem in $destinationList) {
            $destValue = $null
            if ($destItem -is [PSCustomObject]) {
                $destValue = $destItem.destination
            }
            elseif ($destItem -is [hashtable]) {
                $destValue = $destItem['destination']
            }
            
            if ($destValue -and $destValue -notin $destinations) {
                $destinations += $destValue
            }
        }
    }
    
    return $destinations
}

function Get-SafeTerraformName {
    <#
    .SYNOPSIS
        Convert name to safe terraform resource name and ensure uniqueness
    #>
    param(
        [string]$Name,
        [string]$Prefix = 'resource'
    )
    
    $safe = $Name -replace '\*', 'wildcard'
    # Replace non-alphanumeric with underscore
    $safe = $safe -replace '[^a-zA-Z0-9_]', '_'
    # Remove multiple consecutive underscores
    $safe = $safe -replace '_+', '_'
    # Strip leading/trailing underscores
    $safe = $safe.Trim('_')
    # Ensure it doesn't start with a number
    if ($safe -and $safe[0] -match '\d') {
        $safe = "${Prefix}_$safe"
    }
    
    # Handle duplicates by adding counter
    $originalSafe = $safe
    $counter = 1
    while ($script:UsedNames.ContainsKey($safe)) {
        $safe = "${originalSafe}_$counter"
        $counter++
    }
    
    $script:UsedNames[$safe] = $true
    return $safe
}

# =============================================================================
# SHARED VALUE EXTRACTION  (-ExtractLocals)
# =============================================================================
#
# !! KEEP IN SYNC WITH THE EMITTERS !!
#
# The tool emits every resource TWICE:
#   1. the default literal path (catalogue is $null), and
#   2. the -ExtractLocals path, which hoists repeated values into a `locals`
#      block and emits `local.*` references instead.
#
# Build-SharedValueCatalog below COLLECTS the values; these five call sites
# REFERENCE them. Both halves must be updated together:
#
#   New-ApplicationResource      locations[]                    -> resource_locations
#   New-AccessRuleBlock          advanced_settings
#                                  .domain_overrides[]
#                                  .location_ids[]              -> resource_locations
#   New-AccessRuleBlock          rules[] (TYPE_USERGROUP)       -> users / user_metadata
#   New-RoutingDomainResource    location_ids[]                 -> resource_locations
#   New-SessionPolicyRuleBlock   condition[] (TYPE_USERGROUP)   -> users / user_metadata
#
# Adding a field that carries a resource-location UUID or a user/group directory
# token, without extending BOTH halves, fails QUIETLY: the -ExtractLocals output
# simply keeps the literal, which is still valid HCL and still plans clean. The
# collapse-count assertions in e2e/tooling/run-spa-manager-roundtrip.sh exist to
# catch exactly that.
#
# Everything here is built to be plan-neutral: when a construct cannot be
# reproduced byte-for-byte from the catalogue, the resolver returns $null and the
# caller falls back to the literal emission.
# =============================================================================

function Get-SharedPropValue {
    <#
    .SYNOPSIS
        Property accessor for the shared-value catalogue

    .DESCRIPTION
        Script-scoped twin of the Get-PropValue helper that each emitter defines
        locally. Declared once here because the catalogue walks every resource
        type and cannot rely on any single emitter's nested copy.
    #>
    param([object]$Obj, [string]$PropName, [object]$Default = $null)

    if ($Obj -is [PSCustomObject]) {
        $val = $Obj.$PropName
        if ($null -ne $val) { return $val }
    }
    elseif ($Obj -is [hashtable]) {
        if ($Obj.ContainsKey($PropName)) { return $Obj[$PropName] }
    }
    return $Default
}

function New-OrdinalOrderedDictionary {
    <#
    .SYNOPSIS
        An insertion-ordered, case-SENSITIVE dictionary

    .DESCRIPTION
        `[ordered]@{}` is case-insensitive, so two keys differing only in case
        collapse into one. Directory display names and tokens are case-bearing
        data we must round-trip exactly, so the shared-value catalogue and every
        map derived from API data use an Ordinal comparer instead.
    #>
    return [System.Collections.Specialized.OrderedDictionary]::new([System.StringComparer]::Ordinal)
}

function ConvertTo-PropertyMap {
    <#
    .SYNOPSIS
        Normalise a PSCustomObject / hashtable into an ordered name->value map

    .DESCRIPTION
        Preserves declaration order so generated locals keys are stable across
        runs — the golden-file test compares output byte-for-byte.
    #>
    param([object]$Obj)

    # Ordinal: a plain [ordered]@{} is case-insensitive, which would silently
    # merge display names that differ only in case ("Sales Team" / "SALES TEAM")
    # into one entry and emit the wrong one.
    $map = New-OrdinalOrderedDictionary
    if ($null -eq $Obj) { return $map }

    if ($Obj -is [PSCustomObject]) {
        foreach ($prop in $Obj.PSObject.Properties) { $map[$prop.Name] = $prop.Value }
    }
    elseif ($Obj -is [System.Collections.IDictionary]) {
        foreach ($k in @($Obj.Keys)) { $map[[string]$k] = $Obj[$k] }
    }
    return $map
}

# HCL identifiers that cannot be used bare as an object-constructor key or as an
# attribute name in a `local.<map>.<key>` traversal.
$script:HclReservedWords = @('for', 'if', 'in', 'else', 'endfor', 'endif', 'true', 'false', 'null')

function Get-SharedLocalName {
    <#
    .SYNOPSIS
        Convert a display name into a safe, unique `locals` map key

    .DESCRIPTION
        Same sanitisation as Get-SafeTerraformName but tracked in
        $script:UsedLocalNames, so locals keys and resource names occupy
        separate namespaces.

        Also prefixes HCL keywords: a key literally named `for` turns an object
        constructor into a for-expression, so `{ for = { ... } }` is a parse
        error rather than a map with one entry.
    #>
    param(
        [string]$Name,
        [string]$Prefix = 'item'
    )

    $safe = $Name -replace '\*', 'wildcard'
    $safe = $safe -replace '[^a-zA-Z0-9_]', '_'
    $safe = $safe -replace '_+', '_'
    $safe = $safe.Trim('_')

    if ([string]::IsNullOrEmpty($safe)) { $safe = $Prefix }
    if ($safe[0] -match '\d') { $safe = "${Prefix}_$safe" }
    # Case-sensitive: HCL keywords are lowercase, so `For` is a legal key.
    if ($script:HclReservedWords -ccontains $safe) { $safe = "${Prefix}_$safe" }

    $originalSafe = $safe
    $counter = 1
    while ($script:UsedLocalNames.ContainsKey($safe)) {
        $safe = "${originalSafe}_$counter"
        $counter++
    }

    $script:UsedLocalNames[$safe] = $true
    return $safe
}

function Get-UserGroupRuleEntries {
    <#
    .SYNOPSIS
        Yield every TYPE_USERGROUP entry across access and session policies

    .DESCRIPTION
        Access policies carry them in access_rules[].rules[]; session policies in
        rule[].condition[]. Both shapes expose the same values[]/metadata pair, so
        the catalogue and the resolver treat them identically.
    #>

    $entries = @()

    $apData = Get-ResourceData 'access_policies'
    if ($apData -and $apData.ContainsKey('access_policies')) {
        foreach ($policy in $apData['access_policies']) {
            foreach ($accessRule in @(Get-SharedPropValue $policy 'access_rules' @())) {
                foreach ($r in @(Get-SharedPropValue $accessRule 'rules' @())) {
                    if ((Get-SharedPropValue $r 'type' '') -eq 'TYPE_USERGROUP') { $entries += $r }
                }
            }
        }
    }

    $spData = Get-ResourceData 'session_policies'
    if ($spData -and $spData.ContainsKey('session_policies')) {
        foreach ($policy in $spData['session_policies']) {
            # 'generic_rules' is what the session-policy data source emits and what
            # New-SessionPolicyResource reads; keep the two in step.
            foreach ($rule in @(Get-SharedPropValue $policy 'generic_rules' @())) {
                foreach ($c in @(Get-SharedPropValue $rule 'condition' @())) {
                    if ((Get-SharedPropValue $c 'type' '') -eq 'TYPE_USERGROUP') { $entries += $c }
                }
            }
        }
    }

    return $entries
}

function Register-SharedIdentity {
    <#
    .SYNOPSIS
        Add one (display name, comma-joined tokens) pair to the catalogue

    .DESCRIPTION
        Applies the key derivation and the round-trip guard in one place, so a
        pair the tool cannot reproduce exactly is silently skipped rather than
        catalogued and later emitted wrong.
    #>
    param(
        [hashtable]$Catalog,
        [string]$Name,
        [string]$Joined
    )

    if ([string]::IsNullOrEmpty($Joined)) { return }
    $identityKey = "$Name`0$Joined"
    if ($Catalog.Identities.Contains($identityKey)) { return }

    $tokens = @($Joined -split ',')
    # join(",", tokens) must reproduce the original string exactly, otherwise the
    # derived user_metadata local would not match what the API returned.
    if (($tokens -join ',') -cne $Joined) { return }
    # An empty token (leading, trailing or doubled comma) is not extractable: the
    # literal session-policy path drops falsy items from values[], so a collapsed
    # `local.users.<k>.tokens` would carry one element the literal path does not
    # and the two emission modes would plan differently.
    foreach ($token in $tokens) {
        if ([string]::IsNullOrEmpty($token)) { return }
    }

    $Catalog.Identities[$identityKey] = @{
        Key    = Get-SharedLocalName -Name $Name -Prefix 'user'
        Name   = $Name
        Tokens = $tokens
    }
}

function Build-SharedLocationCatalog {
    <#
    .SYNOPSIS
        The resource-location half of the -ExtractLocals catalogue

    .DESCRIPTION
        Returns an ordered dictionary, uuid -> @{ Key; Name; Uuid }.

        Keys are case-insensitive: a UUID is case-insensitive by spec, so the
        same location reported as ...ABC and ...abc must share one entry.

        Ordered, so Keys enumerates in discovery order and key assignment is
        reproducible run-to-run (the golden-file test compares bytes).

        Only locations referenced MORE THAN ONCE are catalogued. Hoisting a
        location used in exactly one place trades a literal for a locals entry
        plus a reference — two lines of config and one indirection to buy
        nothing, since there is no second site to keep in sync. It is worst for
        a location the API only ever reported through a routing domain: that
        has no name, so the entry reads `loc_<uuid> = { uuid = "<uuid>" }` and
        the reference is longer than the UUID it replaces.
    #>

    $locations = [ordered]@{}

    # Applications are the only source carrying both name and uuid, so they seed
    # the catalogue; routing domains and domain overrides contribute uuid-only
    # entries afterwards.
    $locationNames = [ordered]@{}   # uuid -> distinct names seen
    # uuid -> distinct literal spellings seen. Case-insensitive keys, like
    # $locationNames, so every spelling of one location gathers under one entry.
    $locationCasings = [ordered]@{}
    # uuid -> how many times it was referenced anywhere. Counts REFERENCES, not
    # distinct sites: the same uuid twice in one application's locations[] is
    # still two places a later edit would have to touch.
    $locationRefCounts = [ordered]@{}

    $noteLocation = {
        param([string]$Uuid, [string]$Name)
        if ([string]::IsNullOrEmpty($Uuid)) { return }
        if (-not $locationNames.Contains($Uuid)) { $locationNames[$Uuid] = @() }
        if (-not $locationCasings.Contains($Uuid)) { $locationCasings[$Uuid] = @() }
        if (-not $locationRefCounts.Contains($Uuid)) { $locationRefCounts[$Uuid] = 0 }
        $locationRefCounts[$Uuid]++
        # -cnotcontains: record every distinct SPELLING. A uuid is case-insensitive
        # by spec, so the API may report one location as ...ABC here and ...abc
        # there; Terraform compares the strings, so the two are not interchangeable
        # in generated config.
        if ($locationCasings[$Uuid] -cnotcontains $Uuid) {
            $locationCasings[$Uuid] = @($locationCasings[$Uuid]) + $Uuid
        }
        # -cnotcontains: a case-only rename ("DC East" -> "DC EAST") is still a
        # conflict, and -notcontains would miss it and silently keep whichever
        # casing was seen first.
        if (-not [string]::IsNullOrEmpty($Name) -and $locationNames[$Uuid] -cnotcontains $Name) {
            $locationNames[$Uuid] = @($locationNames[$Uuid]) + $Name
        }
    }

    $appsData = Get-ResourceData 'applications'
    if ($appsData -and $appsData.ContainsKey('applications')) {
        foreach ($app in $appsData['applications']) {
            foreach ($location in @(Get-SharedPropValue $app 'locations' @())) {
                if ($location -is [PSCustomObject] -or $location -is [hashtable]) {
                    & $noteLocation ([string](Get-SharedPropValue $location 'uuid' '')) ([string](Get-SharedPropValue $location 'name' ''))
                }
            }
        }
    }

    $rdData = Get-ResourceData 'routing_domains'
    if ($rdData -and $rdData.ContainsKey('routing_domains')) {
        foreach ($domain in $rdData['routing_domains']) {
            foreach ($uuid in @(Get-SharedPropValue $domain 'location_ids' @())) {
                & $noteLocation ([string]$uuid) ''
            }
        }
    }

    $apDataLoc = Get-ResourceData 'access_policies'
    if ($apDataLoc -and $apDataLoc.ContainsKey('access_policies')) {
        foreach ($policy in $apDataLoc['access_policies']) {
            foreach ($accessRule in @(Get-SharedPropValue $policy 'access_rules' @())) {
                $advanced = Get-SharedPropValue $accessRule 'advanced_settings'
                foreach ($override in @(Get-SharedPropValue $advanced 'domain_overrides' @())) {
                    foreach ($uuid in @(Get-SharedPropValue $override 'location_ids' @())) {
                        & $noteLocation ([string]$uuid) ''
                    }
                }
            }
        }
    }

    foreach ($uuid in @($locationNames.Keys)) {
        if ($locationRefCounts[$uuid] -lt 2) {
            # Used once: there is nothing to keep in sync, so the literal is the
            # smaller and clearer output. No warning — this is the expected
            # outcome for a one-off location, not a case the tool gave up on.
            continue
        }
        $casings = @($locationCasings[$uuid])
        if ($casings.Count -gt 1) {
            # One locals entry can hold only one spelling, and substituting it at
            # the other site would change that attribute's string — the plan would
            # show a diff the literal output does not have. Leave them all inline.
            Write-WarningMessage "Resource location '$uuid' is reported in more than one letter case ($($casings -join ', ')); left inline."
            continue
        }
        $names = @($locationNames[$uuid])
        if ($names.Count -gt 1) {
            # The same resource location reported under two different names: we
            # cannot collapse it without picking one and changing the other, so
            # leave every reference literal.
            Write-WarningMessage "Resource location '$uuid' has conflicting names ($($names -join ', ')); left inline."
            continue
        }
        $name = if ($names.Count -eq 1) { $names[0] } else { '' }
        $key = if ([string]::IsNullOrEmpty($name)) {
            Get-SharedLocalName -Name "loc_$uuid" -Prefix 'location'
        }
        else {
            Get-SharedLocalName -Name $name -Prefix 'location'
        }
        $locations[$uuid] = @{ Key = $key; Name = $name; Uuid = $uuid }
    }

    return $locations
}

function Build-SharedValueCatalog {
    <#
    .SYNOPSIS
        Pass 1 of -ExtractLocals: collect every repeatable value into a catalogue

    .DESCRIPTION
        Walks the in-memory API data ($script:ResourceData) — never generated HCL
        — and returns:

            @{
              Locations  = [ordered] uuid -> @{ Key; Name; Uuid }
              Identities = [ordered] "<name>\0<joined>" -> @{ Key; Name; Tokens }
            }

        The two halves are collected independently; see
        Build-SharedLocationCatalog for the location rules.
    #>

    $catalog = @{
        Locations  = Build-SharedLocationCatalog
        # Ordinal, unlike Locations: display names and directory tokens are
        # case-bearing and must round-trip exactly.
        Identities = New-OrdinalOrderedDictionary
    }

    # One catalogue entry per (display name, comma-joined token list) pair, so the
    # same display name with two different token sets yields two entries.
    foreach ($entry in Get-UserGroupRuleEntries) {
        $metadata = ConvertTo-PropertyMap (Get-SharedPropValue $entry 'metadata')
        foreach ($name in $metadata.Keys) {
            Register-SharedIdentity -Catalog $catalog -Name $name -Joined ([string]$metadata[$name])
        }
    }

    return $catalog
}

function Resolve-LocationRef {
    <#
    .SYNOPSIS
        Render one resource-location UUID as a locals reference or a literal
    #>
    param([string]$Uuid)

    if ($null -ne $script:SharedCatalog -and $script:SharedCatalog.Locations.Contains($Uuid)) {
        return "local.resource_locations.$($script:SharedCatalog.Locations[$Uuid].Key).uuid"
    }
    return "`"$(ConvertTo-EscapedTerraformString $Uuid)`""
}

function ConvertTo-LocationIdList {
    <#
    .SYNOPSIS
        Render a location_ids list, substituting locals references where possible

    .DESCRIPTION
        Mirrors ConvertTo-TerraformStringList — same falsy-item skip, same `,`
        separator, and both escape their items — so a catalogue miss falls back
        to a literal list byte-identical to the one the default path emits.
    #>
    param([object[]]$Uuids)

    if ($null -eq $Uuids) { return 'null' }
    $items = @()
    foreach ($uuid in $Uuids) {
        if ($uuid) { $items += Resolve-LocationRef ([string]$uuid) }
    }
    if ($items.Count -eq 0) { return '[]' }
    return '[' + ($items -join ',') + ']'
}

function Resolve-UserGroupRuleRefs {
    <#
    .SYNOPSIS
        Render a TYPE_USERGROUP rule's values/metadata as locals references

    .DESCRIPTION
        Returns @{ Values = '<expr>'; Metadata = '<expr>' }, or $null when the
        rule cannot be provably reconstructed from the catalogue — in which case
        the caller emits the original literals.

        Extractable requires ALL of:
          1. every metadata key resolves to a catalogue entry;
          2. each entry's tokens appear in values[] contiguously and in order;
          3. concatenating the entries, ordered by their start index in values[],
             reproduces values[] exactly (no leftovers, no duplicates).

        (2) and (3) together are what make the rewrite plan-neutral.
    #>
    param([object]$Rule)

    if ($null -eq $script:SharedCatalog) { return $null }

    $values = @(Get-SharedPropValue $Rule 'values' @())
    if ($values.Count -eq 0) { return $null }

    $metadata = ConvertTo-PropertyMap (Get-SharedPropValue $Rule 'metadata')
    if ($metadata.Count -eq 0) { return $null }

    $placed = @()
    foreach ($name in $metadata.Keys) {
        $joined = [string]$metadata[$name]
        $identityKey = "$name`0$joined"
        if (-not $script:SharedCatalog.Identities.Contains($identityKey)) { return $null }

        $identity = $script:SharedCatalog.Identities[$identityKey]
        $tokens = @($identity.Tokens)

        # Locate the tokens as a contiguous, in-order run inside values[].
        $startIndex = -1
        for ($i = 0; $i -le ($values.Count - $tokens.Count); $i++) {
            $match = $true
            for ($j = 0; $j -lt $tokens.Count; $j++) {
                if ([string]$values[$i + $j] -cne [string]$tokens[$j]) { $match = $false; break }
            }
            if ($match) { $startIndex = $i; break }
        }
        if ($startIndex -lt 0) { return $null }

        $placed += @{ Start = $startIndex; Identity = $identity }
    }

    # -Stable matters when two identities share a Start, which happens when
    # several display names map to the very same token run. Sort-Object is
    # otherwise free to reorder ties — .NET's introsort only looks stable below
    # 17 elements, where it falls back to insertion sort — and that would swap
    # the concat()/merge() arguments between PowerShell versions for identical
    # input. Terraform does not care (concat of equal runs and merge of maps are
    # order-insensitive), but the golden files do.
    $ordered = @($placed | Sort-Object -Stable { $_.Start })

    # Rebuild values[] from the catalogue and require an exact match. This is the
    # single check that rules out overlaps, gaps and stray extra values.
    $rebuilt = @()
    foreach ($p in $ordered) { $rebuilt += $p.Identity.Tokens }
    if ($rebuilt.Count -ne $values.Count) { return $null }
    for ($i = 0; $i -lt $values.Count; $i++) {
        if ([string]$rebuilt[$i] -cne [string]$values[$i]) { return $null }
    }

    $tokenRefs = @($ordered | ForEach-Object { "local.users.$($_.Identity.Key).tokens" })
    $metaRefs = @($ordered | ForEach-Object { "local.user_metadata.$($_.Identity.Key)" })

    if ($tokenRefs.Count -eq 1) {
        return @{ Values = $tokenRefs[0]; Metadata = $metaRefs[0] }
    }
    return @{
        Values   = 'concat(' + ($tokenRefs -join ', ') + ')'
        Metadata = 'merge(' + ($metaRefs -join ', ') + ')'
    }
}

function New-SharedValuesLocalsBlock {
    <#
    .SYNOPSIS
        Render the `locals` block that the local.* references point at

    .DESCRIPTION
        Returns an empty array when the catalogue holds nothing, so an
        -ExtractLocals run against a tenant with no shared values produces the
        same file as a plain run.
    #>
    param([hashtable]$Catalog)

    if ($null -eq $Catalog) { return @() }
    $hasLocations = $Catalog.Locations.Count -gt 0
    $hasIdentities = $Catalog.Identities.Count -gt 0
    if (-not $hasLocations -and -not $hasIdentities) { return @() }

    $lines = @()
    $lines += '# ============================================================================='
    $lines += '# SHARED VALUES'
    $lines += '# Edit a resource location UUID or a user''s tokens here and every reference'
    $lines += '# below picks it up. Generated by spa_manager.ps1 -List -ExtractLocals.'
    $lines += '# ============================================================================='
    $lines += 'locals {'

    if ($hasLocations) {
        $lines += '  resource_locations = {'
        foreach ($uuid in $Catalog.Locations.Keys) {
            $loc = $Catalog.Locations[$uuid]
            $lines += "    $($loc.Key) = {"
            if (-not [string]::IsNullOrEmpty($loc.Name)) {
                $lines += "      name = `"$(ConvertTo-EscapedTerraformString $loc.Name)`""
            }
            $lines += "      uuid = `"$(ConvertTo-EscapedTerraformString $loc.Uuid)`""
            $lines += '    }'
        }
        $lines += '  }'
    }

    if ($hasIdentities) {
        if ($hasLocations) { $lines += '' }
        $lines += '  users = {'
        foreach ($identityKey in $Catalog.Identities.Keys) {
            $identity = $Catalog.Identities[$identityKey]
            $lines += "    $($identity.Key) = {"
            $lines += "      name = `"$(ConvertTo-EscapedTerraformString $identity.Name)`""
            $lines += '      tokens = ['
            foreach ($token in $identity.Tokens) {
                $lines += "        `"$(ConvertTo-EscapedTerraformString $token)`","
            }
            $lines += '      ]'
            $lines += '    }'
        }
        $lines += '  }'
        $lines += ''
        $lines += '  # Derived: the metadata fragment each TYPE_USERGROUP rule merges in.'
        $lines += '  # Do not edit — change `users` above instead. Deriving it is what stops'
        $lines += '  # a rule''s values[] and metadata drifting apart.'
        $lines += '  user_metadata = { for k, u in local.users : k => { (u.name) = join(",", u.tokens) } }'
    }

    $lines += '}'
    $lines += ''
    return $lines
}

function ConvertTo-EscapedTerraformString {
    <#
    .SYNOPSIS
        Escape string for terraform configuration

    .DESCRIPTION
        Everything this escapes is tenant data, so it must survive the round trip
        as the literal text the API returned.

        `${` and `%{` open a template interpolation and a template directive. An
        unescaped one is not a syntax error, so terraform fmt accepts the file and
        the gate in Confirm-GeneratedHclParses stays quiet; terraform then EVALUATES
        it at plan time. A group called `Sales ${1 + 1} Team` would silently become
        `Sales 2 Team`, and with -ExtractLocals that string is the user_metadata map
        KEY, so the wrong key goes to the service. HCL's own escapes for the two
        sigils are `$${` and `%%{`.
    #>
    param([object]$Value)

    if ($null -eq $Value) {
        return ""
    }

    $s = [string]$Value
    # Escape backslashes first (before other escapes)
    $s = $s -replace '\\', '\\'
    # Escape quotes
    $s = $s -replace '"', '\"'
    # Neutralise the template sigils (see .DESCRIPTION). '$$' is a literal '$'
    # in a -replace substitution, so the replacement text below is '$${' / '%%{'.
    $s = $s -replace '\$\{', '$$$${'
    $s = $s -replace '%\{', '%%{'
    # Escape newlines
    $s = $s -replace "`r`n", '\n'
    $s = $s -replace "`n", '\n'
    $s = $s -replace "`r", '\r'
    return $s
}

function ConvertTo-TerraformStringList {
    <#
    .SYNOPSIS
        Print list of strings as a single string using double quotes
    #>
    param([string[]]$Values)
    
    if ($null -eq $Values) {
        return "null"
    }
    
    $items = @()
    foreach ($item in $Values) {
        if ($item) {
            $items += "`"$(ConvertTo-EscapedTerraformString $item)`""
        }
    }
    
    $joined = $items -join ','
    if ($joined) {
        return "[$joined]"
    }
    else {
        return "[]"
    }
}

function ConvertTo-HclDict {
    <#
    .SYNOPSIS
        Format a PowerShell hashtable as HCL syntax with proper double quotes
    #>
    param([object]$Dict)
    
    if ($null -eq $Dict) {
        return "null"
    }
    
    # Convert PSCustomObject to a dictionary if needed.
    #
    # Ordered on purpose: a plain @{} enumerates its keys in an order PowerShell
    # does not guarantee between runs, so the same tenant could produce a
    # different key order on every discovery. HCL does not care, but it made
    # generated files churn in diffs and the golden-file test flaky.
    # PSCustomObject property order is the API's JSON order; plain hashtables
    # have no order of their own, so those keys are sorted.
    #
    # Ordinal, not [ordered]@{}: the latter is case-INSENSITIVE, so copying a
    # case-sensitive source into it drops every key that differs from an earlier
    # one only in case — "Sales Team" and "SALES TEAM" would collapse to one
    # entry, and the surviving value would be the second one under the first
    # one's position. That would undo the whole point of the Ordinal branch below.
    $hashTable = New-OrdinalOrderedDictionary
    if ($Dict -is [PSCustomObject]) {
        $Dict.PSObject.Properties | ForEach-Object {
            $hashTable[$_.Name] = $_.Value
        }
    }
    elseif ($Dict -is [System.Collections.Specialized.OrderedDictionary]) {
        foreach ($key in $Dict.Keys) { $hashTable[[string]$key] = $Dict[$key] }
    }
    elseif ($Dict -is [hashtable]) {
        foreach ($key in ($Dict.Keys | Sort-Object)) { $hashTable[[string]$key] = $Dict[$key] }
    }
    else {
        # If it's not a dict, try to escape it as a string
        return "`"$(ConvertTo-EscapedTerraformString $Dict)`""
    }
    
    if ($hashTable.Count -eq 0) {
        return "{}"
    }
    
    # Convert dictionary to HCL format with proper escaping
    $items = @()
    foreach ($key in $hashTable.Keys) {
        $value = $hashTable[$key]
        
        # Skip null/None values - they should not appear in Terraform configuration
        if ($null -eq $value) {
            continue
        }
        
        $escapedKey = ConvertTo-EscapedTerraformString $key
        
        # Handle different value types
        if ($value -is [bool]) {
            $escapedValue = $value.ToString().ToLower()
            $items += "`"$escapedKey`" = $escapedValue"
        }
        elseif ($value -is [int] -or $value -is [long] -or $value -is [double] -or $value -is [float]) {
            $items += "`"$escapedKey`" = $value"
        }
        elseif ($value -is [hashtable] -or $value -is [PSCustomObject]) {
            # Nested dictionary - recursively format
            $nestedHcl = ConvertTo-HclDict $value
            $items += "`"$escapedKey`" = $nestedHcl"
        }
        elseif ($value -is [array]) {
            # List values
            $listItems = @()
            foreach ($item in $value) {
                if ($item -is [hashtable] -or $item -is [PSCustomObject]) {
                    $listItems += ConvertTo-HclDict $item
                }
                else {
                    $listItems += "`"$(ConvertTo-EscapedTerraformString $item)`""
                }
            }
            $listStr = "[$($listItems -join ', ')]"
            $items += "`"$escapedKey`" = $listStr"
        }
        else {
            # String or other types - treat as string
            $escapedValue = ConvertTo-EscapedTerraformString $value
            $items += "`"$escapedKey`" = `"$escapedValue`""
        }
    }
    
    return "{ $($items -join ', ') }"
}

function ConvertTo-HclMap {
    <#
    .SYNOPSIS
        Format a PowerShell hashtable as HCL map syntax with unquoted keys
    #>
    param([object]$Dict)
    
    if ($null -eq $Dict) {
        return "null"
    }
    
    # Convert PSCustomObject to a dictionary if needed.
    #
    # Ordered on purpose: a plain @{} enumerates its keys in an order PowerShell
    # does not guarantee between runs, so the same tenant could produce a
    # different key order on every discovery. HCL does not care, but it made
    # generated files churn in diffs and the golden-file test flaky.
    # PSCustomObject property order is the API's JSON order; plain hashtables
    # have no order of their own, so those keys are sorted.
    #
    # Ordinal for the same reason as ConvertTo-HclDict: [ordered]@{} is
    # case-insensitive and would silently merge keys that differ only in case.
    $hashTable = New-OrdinalOrderedDictionary
    if ($Dict -is [PSCustomObject]) {
        $Dict.PSObject.Properties | ForEach-Object {
            $hashTable[$_.Name] = $_.Value
        }
    }
    elseif ($Dict -is [System.Collections.Specialized.OrderedDictionary]) {
        foreach ($key in $Dict.Keys) { $hashTable[[string]$key] = $Dict[$key] }
    }
    elseif ($Dict -is [hashtable]) {
        foreach ($key in ($Dict.Keys | Sort-Object)) { $hashTable[[string]$key] = $Dict[$key] }
    }
    else {
        # If it's not a dict, try to escape it as a string
        return "`"$(ConvertTo-EscapedTerraformString $Dict)`""
    }
    
    if ($hashTable.Count -eq 0) {
        return "{}"
    }
    
    # Convert dictionary to HCL format with unquoted keys for map interpretation
    $items = @()
    foreach ($key in $hashTable.Keys) {
        $value = $hashTable[$key]
        
        # Skip null/None values - they should not appear in Terraform configuration
        if ($null -eq $value) {
            continue
        }
        
        # Use unquoted key for map interpretation (key must be valid identifier)
        $safeKey = [string]$key
        
        # Handle different value types
        if ($value -is [bool]) {
            $escapedValue = $value.ToString().ToLower()
            $items += "$safeKey = $escapedValue"
        }
        elseif ($value -is [int] -or $value -is [long] -or $value -is [double] -or $value -is [float]) {
            $items += "$safeKey = $value"
        }
        elseif ($value -is [hashtable] -or $value -is [PSCustomObject]) {
            # Nested dictionary - recursively format as map
            $nestedHcl = ConvertTo-HclMap $value
            $items += "$safeKey = $nestedHcl"
        }
        elseif ($value -is [array]) {
            # List values
            $listItems = @()
            foreach ($item in $value) {
                if ($item -is [hashtable] -or $item -is [PSCustomObject]) {
                    $listItems += ConvertTo-HclMap $item
                }
                else {
                    $listItems += "`"$(ConvertTo-EscapedTerraformString $item)`""
                }
            }
            $listStr = "[$($listItems -join ', ')]"
            $items += "$safeKey = $listStr"
        }
        else {
            # String or other types - treat as string
            $escapedValue = ConvertTo-EscapedTerraformString $value
            $items += "$safeKey = `"$escapedValue`""
        }
    }
    
    return "{ $($items -join ', ') }"
}

function ConvertTo-SsoNormalized {
    <#
    .SYNOPSIS
        Normalize SSO hashtable values: parse JSON-encoded strings into native arrays
        and recursively convert PSCustomObject items to hashtables for ConvertTo-HclMap.
        API already returns snake_case keys so no key renaming is needed.
    #>
    param([hashtable]$SsoDict)

    if ($null -eq $SsoDict -or $SsoDict.Count -eq 0) {
        return $SsoDict
    }

    $result = @{}
    foreach ($k in $SsoDict.Keys) {
        $val = $SsoDict[$k]

        # API quirk: custom_attributes (and potentially other fields) may arrive
        # as a JSON-encoded string like "[]" or "[{...}]" instead of a native array.
        # Parse it into a real array so ConvertTo-HclMap emits [] not "[]".
        if ($val -is [string] -and $val.TrimStart().StartsWith('[')) {
            try {
                $parsed = $val | ConvertFrom-Json -Depth 100
                # ConvertFrom-Json returns $null for "[]" in some PS versions; normalise to empty array
                if ($null -eq $parsed) { $val = @() } else { $val = @($parsed) }
            }
            catch {
                # Not valid JSON — keep the original string value
            }
        }

        # Recursively normalize array items (e.g. custom_attributes list entries)
        if ($val -is [array]) {
            $converted = @()
            foreach ($item in $val) {
                if ($item -is [hashtable]) {
                    $converted += ConvertTo-SsoNormalized $item
                }
                elseif ($item -is [PSCustomObject]) {
                    $h = @{}
                    $item.PSObject.Properties | ForEach-Object { $h[$_.Name] = $_.Value }
                    $converted += ConvertTo-SsoNormalized $h
                }
                else {
                    $converted += $item
                }
            }
            $result[$k] = $converted
        }
        elseif ($val -is [PSCustomObject]) {
            $h = @{}
            $val.PSObject.Properties | ForEach-Object { $h[$_.Name] = $_.Value }
            $result[$k] = ConvertTo-SsoNormalized $h
        }
        else {
            $result[$k] = $val
        }
    }
    return $result
}

# =============================================================================
# RESOURCE GENERATION FUNCTIONS
# =============================================================================

function New-ApplicationResource {
    <#
    .SYNOPSIS
        Generate terraform resource block for citrixspa_application (without read-only fields)
    
    .DESCRIPTION
        This method handles different field types appropriately:
        - Retains empty strings (e.g., description = "")
        - Retains empty lists/maps when explicitly set to []/{} 
        - Excludes null/None values to let provider use defaults
        - Adds depends_on blocks for routing domain dependencies
    
    .PARAMETER App
        Application data dictionary/object
    
    .PARAMETER RoutingDomainFqdnToResource
        Mapping of routing domain FQDNs to Terraform resource names
    #>
    param(
        [object]$App,
        [hashtable]$RoutingDomainFqdnToResource = @{}
    )
    
    # Helper function to get property value from PSCustomObject or hashtable
    function Get-PropValue($obj, $propName, $default = $null) {
        if ($obj -is [PSCustomObject]) {
            $val = $obj.$propName
            if ($null -ne $val) { return $val }
        }
        elseif ($obj -is [hashtable]) {
            if ($obj.ContainsKey($propName)) { return $obj[$propName] }
        }
        return $default
    }
    
    $name = Get-PropValue $App 'name' ''
    $safeName = Get-SafeTerraformName -Name $name -Prefix 'app'
    
    # Required fields
    $appId = ConvertTo-EscapedTerraformString (Get-PropValue $App 'id' '')
    $appName = ConvertTo-EscapedTerraformString (Get-PropValue $App 'name' '')
    $appType = ConvertTo-EscapedTerraformString (Get-PropValue $App 'type' '')
    
    # Handle optional fields
    $optionalFields = @()
    
    # Special handling for description field
    $description = Get-PropValue $App 'description'
    if ($null -ne $description) {
        $optionalFields += "  description      = `"$(ConvertTo-EscapedTerraformString $description)`""
    }
    
    # Optional string fields
    $stringFields = @(
        @('url', 'url'),
        @('category', 'category'),
        @('template_name', 'template_name'),
        @('icon', 'icon'),
        @('state', 'state')
    )
    foreach ($field in $stringFields) {
        $fieldVal = Get-PropValue $App $field[0]
        if ($null -ne $fieldVal) {
            $tfName = $field[1].PadRight(15)
            $optionalFields += "  $tfName = `"$(ConvertTo-EscapedTerraformString $fieldVal)`""
        }
    }
    
    # Boolean attributes
    $boolFields = @(
        @('hidden', 'hidden'),
        @('agentless_access', 'agentless_access'),
        @('mobile_security', 'mobile_security'),
        @('sbs_only_launch', 'sbs_only_launch'),
        @('using_template', 'using_template')
    )
    foreach ($field in $boolFields) {
        $fieldVal = Get-PropValue $App $field[0]
        if ($null -ne $fieldVal) {
            $tfName = $field[1].PadRight(15)
            $optionalFields += "  $tfName = $($fieldVal.ToString().ToLower())"
        }
    }
    
    # List fields
    $listFields = @(
        @('related_urls', 'related_urls'),
        @('keywords', 'keywords')
    )
    foreach ($field in $listFields) {
        $fieldVal = Get-PropValue $App $field[0]
        if ($null -ne $fieldVal) {
            $tfName = $field[1].PadRight(15)
            $optionalFields += "  $tfName = $(ConvertTo-TerraformStringList $fieldVal)"
        }
    }
    
    # Handle locations
    $locations = Get-PropValue $App 'locations'
    # Force to array to handle single-element arrays from JSON
    $locationsArray = @($locations)
    if ($null -ne $locations -and $locationsArray.Count -gt 0) {
        $locationBlocks = @()
        foreach ($location in $locationsArray) {
            if ($location -is [PSCustomObject] -or $location -is [hashtable]) {
                $rawName = [string](Get-PropValue $location 'name' '')
                $rawUuid = [string](Get-PropValue $location 'uuid' '')
                # -ExtractLocals: only collapse when the catalogue holds this uuid
                # AND the name it recorded matches this one, so the emitted block
                # is byte-identical to the literal it replaces.
                $cataloged = $null
                if ($null -ne $script:SharedCatalog -and $script:SharedCatalog.Locations.Contains($rawUuid)) {
                    $candidate = $script:SharedCatalog.Locations[$rawUuid]
                    # A nameless catalogue entry emits no `name` in the locals block,
                    # so referencing `.name` would not resolve — stay literal.
                    if (-not [string]::IsNullOrEmpty($candidate.Name) -and $candidate.Name -ceq $rawName) {
                        $cataloged = $candidate
                    }
                }
                if ($null -ne $cataloged) {
                    $ref = "local.resource_locations.$($cataloged.Key)"
                    $locationBlocks += "    {`n      name = $ref.name`n      uuid = $ref.uuid`n    }"
                }
                else {
                    $locName = ConvertTo-EscapedTerraformString $rawName
                    $locUuid = ConvertTo-EscapedTerraformString $rawUuid
                    $locationBlocks += "    {`n      name = `"$locName`"`n      uuid = `"$locUuid`"`n    }"
                }
            }
            else {
                $locStr = ConvertTo-EscapedTerraformString $location
                $locationBlocks += "    {`n      name = `"$locStr`"`n      uuid = `"`"`n    }"
            }
        }
        $locationBlocksStr = $locationBlocks -join ",`n"
        $optionalFields += "  locations       = [`n$locationBlocksStr`n  ]"
    }
    
    # Handle SSO field
    $appSso = Get-PropValue $App 'sso'
    # Server-computed SSO fields that must NOT appear in generated Terraform config.
    # Including them causes "Provider produced inconsistent result after apply" errors
    # because the server overwrites them with computed values on every read.
    $ssoComputedFields = @('customer', 'application_id', 'saml_sso_login_url', 'saml_cert_issuer_name')
    if ($null -ne $appSso) {
        if ($appSso -is [hashtable] -or $appSso -is [PSCustomObject]) {
            # Filter out server-computed fields from sso
            $ssoFiltered = @{}
            if ($appSso -is [PSCustomObject]) {
                $appSso.PSObject.Properties | Where-Object { $_.Name -notin $ssoComputedFields } | ForEach-Object {
                    $ssoFiltered[$_.Name] = $_.Value
                }
            }
            else {
                foreach ($k in $appSso.Keys) {
                    if ($k -notin $ssoComputedFields) { $ssoFiltered[$k] = $appSso[$k] }
                }
            }
            $ssoFiltered = ConvertTo-SsoNormalized $ssoFiltered
            $ssoHcl = ConvertTo-HclMap $ssoFiltered
            $optionalFields += "  sso             = $ssoHcl"
        }
        elseif ($appSso -is [string] -and $appSso.Trim()) {
            if ($script:ListDetailsEnabled) {
                try {
                    $ssoDict = $appSso | ConvertFrom-Json -Depth 100
                    $ssoFiltered = @{}
                    if ($ssoDict -is [PSCustomObject]) {
                        $ssoDict.PSObject.Properties | Where-Object { $_.Name -notin $ssoComputedFields } | ForEach-Object {
                            $ssoFiltered[$_.Name] = $_.Value
                        }
                    }
                    $ssoFiltered = ConvertTo-SsoNormalized $ssoFiltered
                    $ssoHcl = ConvertTo-HclMap $ssoFiltered
                    $optionalFields += "  sso             = $ssoHcl"
                }
                catch {
                    $appIdVal = Get-PropValue $App 'id' 'unknown-id'
                    $appNameVal = Get-PropValue $App 'name' 'unknown-name'
                    Write-Host "[WARNING] Invalid JSON in SSO field for application '$appNameVal' (ID: $appIdVal), skipping: $_" -ForegroundColor Yellow
                }
            }
            else {
                $optionalFields += "  sso             = { type = `"$(ConvertTo-EscapedTerraformString $appSso)`" }"
            }
        }
    }
    
    # Handle destination field
    $appDestination = Get-PropValue $App 'destination'
    # Force to array to handle single-element arrays from JSON
    $destinationArray = @($appDestination)
    if ($null -ne $appDestination -and $destinationArray.Count -gt 0) {
        $destinationBlocks = @()
        foreach ($destItem in $destinationArray) {
            if ($destItem -is [PSCustomObject] -or $destItem -is [hashtable]) {
                $destItems = @()
                $props = if ($destItem -is [PSCustomObject]) { $destItem.PSObject.Properties } else { $destItem.GetEnumerator() }
                foreach ($prop in $props) {
                    $k = if ($prop -is [System.Collections.DictionaryEntry]) { $prop.Key } else { $prop.Name }
                    $v = if ($prop -is [System.Collections.DictionaryEntry]) { $prop.Value } else { $prop.Value }
                    $escapedKey = ConvertTo-EscapedTerraformString $k
                    $escapedValue = ConvertTo-EscapedTerraformString $v
                    $destItems += "      $escapedKey = `"$escapedValue`""
                }
                $destinationBlocks += "    {`n$($destItems -join "`n")`n    }"
            }
        }
        $destinationBlocksStr = $destinationBlocks -join ",`n"
        $optionalFields += "  destination     = [`n$destinationBlocksStr`n  ]"
    }
    
    # Handle custom properties map
    $customProperties = Get-PropValue $App 'custom_properties'
    if ($null -ne $customProperties) {
        if (($customProperties -is [hashtable] -and $customProperties.Count -gt 0) -or ($customProperties -is [PSCustomObject])) {
            $mapItems = @()
            $props = if ($customProperties -is [PSCustomObject]) { $customProperties.PSObject.Properties } else { $customProperties.GetEnumerator() }
            foreach ($prop in $props) {
                $k = if ($prop -is [System.Collections.DictionaryEntry]) { $prop.Key } else { $prop.Name }
                $v = if ($prop -is [System.Collections.DictionaryEntry]) { $prop.Value } else { $prop.Value }
                $escapedKey = ConvertTo-EscapedTerraformString $k
                if ($v -is [hashtable] -or $v -is [array] -or $v -is [PSCustomObject]) {
                    $escapedValue = ConvertTo-EscapedTerraformString ($v | ConvertTo-Json -Compress -Depth 100)
                }
                else {
                    $escapedValue = ConvertTo-EscapedTerraformString $v
                }
                $mapItems += "`"$escapedKey`" = `"$escapedValue`""
            }
            $optionalFields += "  custom_properties             = {`n    $($mapItems -join ', ')`n  }"
        }
        else {
            $optionalFields += "  custom_properties             = {}"
        }
    }
    
    # Handle customer domain fields map
    $customerDomainFields = Get-PropValue $App 'customer_domain_fields'
    if ($null -ne $customerDomainFields) {
        if (($customerDomainFields -is [hashtable] -and $customerDomainFields.Count -gt 0) -or ($customerDomainFields -is [PSCustomObject])) {
            $mapItems = @()
            $props = if ($customerDomainFields -is [PSCustomObject]) { $customerDomainFields.PSObject.Properties } else { $customerDomainFields.GetEnumerator() }
            foreach ($prop in $props) {
                $k = if ($prop -is [System.Collections.DictionaryEntry]) { $prop.Key } else { $prop.Name }
                $v = if ($prop -is [System.Collections.DictionaryEntry]) { $prop.Value } else { $prop.Value }
                $escapedKey = ConvertTo-EscapedTerraformString $k
                $escapedValue = ConvertTo-EscapedTerraformString $v
                $mapItems += "`"$escapedKey`" = `"$escapedValue`""
            }
            $optionalFields += "  customer_domain_fields             = {`n    $($mapItems -join ', ')`n  }"
        }
        else {
            $optionalFields += "  customer_domain_fields             = {}"
        }
    }
    
    # Detect routing domain dependencies
    $routingDomainDependencies = @()
    
    # Check related_urls field
    $relatedUrls = Get-PropValue $App 'related_urls' @()
    if ($relatedUrls -and $RoutingDomainFqdnToResource.Count -gt 0) {
        foreach ($url in $relatedUrls) {
            if ($RoutingDomainFqdnToResource.ContainsKey($url)) {
                $rdResourceName = $RoutingDomainFqdnToResource[$url]
                $routingDomainDependencies += "citrixspa_routing_domain.$rdResourceName"
            }
        }
    }
    
    # Check url field
    $appUrl = Get-PropValue $App 'url'
    if ($appUrl -and $RoutingDomainFqdnToResource.Count -gt 0) {
        $domain = Get-DomainFromUrl $appUrl
        if ($domain -and $RoutingDomainFqdnToResource.ContainsKey($domain)) {
            $rdResourceName = $RoutingDomainFqdnToResource[$domain]
            $routingDomainDependencies += "citrixspa_routing_domain.$rdResourceName"
        }
    }
    
    # Check destination field
    $destinations = Get-DestinationsFromApp $App
    if ($destinations -and $RoutingDomainFqdnToResource.Count -gt 0) {
        foreach ($dest in $destinations) {
            if ($RoutingDomainFqdnToResource.ContainsKey($dest)) {
                $rdResourceName = $RoutingDomainFqdnToResource[$dest]
                $routingDomainDependencies += "citrixspa_routing_domain.$rdResourceName"
            }
        }
    }
    
    # Add depends_on block if we found routing domain dependencies
    $dependsOnBlock = ''
    if ($routingDomainDependencies.Count -gt 0) {
        $depsList = $routingDomainDependencies -join ",`n    "
        $dependsOnBlock = "`n`n  depends_on = [`n    $depsList`n  ]"
    }
    
    # Build the resource block
    $optionalPart = ''
    if ($optionalFields.Count -gt 0) {
        $optionalPart = "`n" + ($optionalFields -join "`n")
    }
    
    $resource = Format-ResourceConfig -ResourceType 'application' -Parameters @{
        safe_name = $safeName
        name = $appName
        type = $appType
        optional_fields = $optionalPart
        depends_on = $dependsOnBlock
    }
    
    return @($safeName, $resource)
}

function New-AccessRuleBlock {
    <#
    .SYNOPSIS
        Generate terraform block for an individual access rule
    #>
    param([object]$Rule)
    
    # Helper function to get property value
    function Get-PropValue($obj, $propName, $default = $null) {
        if ($obj -is [PSCustomObject]) {
            $val = $obj.$propName
            if ($null -ne $val) { return $val }
        }
        elseif ($obj -is [hashtable]) {
            if ($obj.ContainsKey($propName)) { return $obj[$propName] }
        }
        return $default
    }
    
    $ruleAttrs = @()
    
    # Required fields
    $name = Get-PropValue $Rule 'name' ''
    if ($name) {
        $ruleAttrs += "      name = `"$(ConvertTo-EscapedTerraformString $name)`""
    }
    
    $priority = Get-PropValue $Rule 'priority'
    if ($null -ne $priority) {
        $ruleAttrs += "      priority = $priority"
    }
    
    $active = Get-PropValue $Rule 'active'
    if ($null -ne $active) {
        $ruleAttrs += "      active = $($active.ToString().ToLower())"
    }
    
    $access = Get-PropValue $Rule 'access' ''
    if ($access) {
        $ruleAttrs += "      access = `"$(ConvertTo-EscapedTerraformString $access)`""
    }
    
    $accessNative = Get-PropValue $Rule 'access_native' ''
    if ($accessNative) {
        $ruleAttrs += "      access_native = `"$(ConvertTo-EscapedTerraformString $accessNative)`""
    }
    
    # Optional fields
    $description = Get-PropValue $Rule 'description'
    if ($null -ne $description) {
        $ruleAttrs += "      description = `"$(ConvertTo-EscapedTerraformString $description)`""
    }
    
    $accessNativeCamel = Get-PropValue $Rule 'accessNative'
    if ($accessNativeCamel) {
        $ruleAttrs += "      access_native = `"$(ConvertTo-EscapedTerraformString $accessNativeCamel)`""
    }
    
    # Advanced settings
    $advancedSettings = Get-PropValue $Rule 'advanced_settings'
    if ($advancedSettings -and ($advancedSettings -is [PSCustomObject] -or $advancedSettings -is [hashtable])) {
        $domainOverrides = Get-PropValue $advancedSettings 'domain_overrides' @()
        if ($domainOverrides -and $domainOverrides.Count -gt 0) {
            $overrideBlocks = @()
            foreach ($override in $domainOverrides) {
                $locationIds = Get-PropValue $override 'location_ids' @()
                # -ExtractLocals swaps each UUID for local.resource_locations.<k>.uuid;
                # without the catalogue Resolve-LocationRef returns the quoted literal.
                $locationIdsStr = (@($locationIds) | ForEach-Object { Resolve-LocationRef ([string]$_) }) -join ', '
                $overrideBlock = @"
        {
          fqdn         = "$(ConvertTo-EscapedTerraformString (Get-PropValue $override 'fqdn' ''))"
          location_ids = [$locationIdsStr]
          type         = "$(ConvertTo-EscapedTerraformString (Get-PropValue $override 'type' ''))"
        }
"@
                $overrideBlocks += $overrideBlock
            }
            $domainOverridesContent = $overrideBlocks -join ",`n"
            $ruleAttrs += @"
      advanced_settings = {
        domain_overrides = [
$domainOverridesContent
        ]
      }
"@
        }
    }
    
    # Conditions
    $conditions = Get-PropValue $Rule 'conditions' @()
    if ($conditions -and $conditions.Count -gt 0) {
        $conditionBlocks = @()
        foreach ($condition in $conditions) {
            # platform_filter is the only attribute a condition carries. Always
            # emit it: the provider stores an absent filter as an empty string
            # (not null), so omitting it would reintroduce a spurious diff after
            # import. user_and_groups is deprecated and no longer emitted —
            # user/group scope is generated as a TYPE_USERGROUP entry in
            # rules[] instead.
            $condLines = @()
            $platformFilter = Get-PropValue $condition 'platform_filter' ''
            $condLines += "          platform_filter = `"$(ConvertTo-EscapedTerraformString $platformFilter)`""
            $condBody = $condLines -join "`n"
            $conditionBlock = @"
        {
$condBody
        }
"@
            $conditionBlocks += $conditionBlock
        }
        $conditionsContent = $conditionBlocks -join ",`n"
        $ruleAttrs += @"
      conditions = [
$conditionsContent
      ]
"@
    }
    
    # Restrictions
    $restrictions = Get-PropValue $Rule 'restrictions'
    if ($restrictions -and ($restrictions -is [PSCustomObject] -or $restrictions -is [hashtable])) {
        $redirectSbs = Get-PropValue $restrictions 'redirect_sbs' $false
        $enhancedSecuritySettings = Get-PropValue $restrictions 'enhanced_security_settings' @{}
        $enhancedHcl = ConvertTo-HclDict $enhancedSecuritySettings
        $ruleAttrs += @"
      restrictions = {
        redirect_sbs                = $($redirectSbs.ToString().ToLower())
        enhanced_security_settings = $enhancedHcl
      }
"@
    }
    
    # Rules (required)
    $rules = Get-PropValue $Rule 'rules' @()
    if ($rules -and $rules.Count -gt 0) {
        $ruleBlocks = @()
        foreach ($r in $rules) {
            $values = Get-PropValue $r 'values' @()
            $valuesStr = ($values | ForEach-Object { "`"$(ConvertTo-EscapedTerraformString $_)`"" }) -join ', '

            # Handle both camelCase (API) and snake_case (terraform) field names
            $tagSource = Get-PropValue $r 'tag_source'
            if (-not $tagSource) { $tagSource = Get-PropValue $r 'tagSource' '' }
            $tagKey = Get-PropValue $r 'tag_key'
            if (-not $tagKey) { $tagKey = Get-PropValue $r 'tagKey' '' }

            $metadata = Get-PropValue $r 'metadata' @{}
            $metadataHcl = ConvertTo-HclDict $metadata

            $valuesExpr = "[$valuesStr]"
            $metadataExpr = $metadataHcl
            # -ExtractLocals: TYPE_USERGROUP rules whose values[]/metadata can be
            # rebuilt exactly from the catalogue become local.* references. Anything
            # else ($null) keeps the literals above.
            if ((Get-PropValue $r 'type' '') -eq 'TYPE_USERGROUP') {
                $refs = Resolve-UserGroupRuleRefs $r
                if ($null -ne $refs) {
                    $valuesExpr = $refs.Values
                    $metadataExpr = $refs.Metadata
                }
            }

            $ruleBlock = @"
        {
          type       = "$(ConvertTo-EscapedTerraformString (Get-PropValue $r 'type' ''))"
          operator   = "$(ConvertTo-EscapedTerraformString (Get-PropValue $r 'operator' ''))"
          tag_source = "$(ConvertTo-EscapedTerraformString $tagSource)"
          tag_key    = "$(ConvertTo-EscapedTerraformString $tagKey)"
          values     = $valuesExpr
          metadata   = $metadataExpr
        }
"@
            $ruleBlocks += $ruleBlock
        }
        $rulesContent = $ruleBlocks -join ",`n"
        $ruleAttrs += @"
      rules = [
$rulesContent
      ]
"@
    }
    else {
        $ruleAttrs += '      rules = []'
    }
    
    # Build the complete rule block
    $ruleContent = $ruleAttrs -join ",`n"
    return @"
    {
$ruleContent
    }
"@
}

function New-AccessPolicyResource {
    <#
    .SYNOPSIS
        Generate terraform resource block for citrixspa_access_policy (without read-only fields)
    
    .DESCRIPTION
        This method handles different field types appropriately:
        - Retains empty strings (e.g., description = "")
        - Excludes null/None values to let provider use defaults
    
    .PARAMETER Policy
        The access policy data from the API
    
    .PARAMETER AppIdToResourceName
        Optional mapping of application IDs to terraform resource names
        (e.g., @{"app-uuid-123" = "app_salesforce"})
        Used to replace hardcoded IDs with resource references
    #>
    param(
        [object]$Policy,
        [hashtable]$AppIdToResourceName = @{}
    )
    
    # Helper function to get property value
    function Get-PropValue($obj, $propName, $default = $null) {
        if ($obj -is [PSCustomObject]) {
            $val = $obj.$propName
            if ($null -ne $val) { return $val }
        }
        elseif ($obj -is [hashtable]) {
            if ($obj.ContainsKey($propName)) { return $obj[$propName] }
        }
        return $default
    }
    
    $name = Get-PropValue $Policy 'name' ''
    $safeName = Get-SafeTerraformName -Name $name -Prefix 'ap'
    
    # Required fields
    $policyId = ConvertTo-EscapedTerraformString (Get-PropValue $Policy 'id' '')
    $policyName = ConvertTo-EscapedTerraformString (Get-PropValue $Policy 'name' '')
    
    # Handle optional fields
    $optionalFields = @()
    
    # Special handling for description field
    $description = Get-PropValue $Policy 'description'
    if ($null -ne $description) {
        $optionalFields += "  description = `"$(ConvertTo-EscapedTerraformString $description)`""
    }
    
    # Boolean field
    $active = Get-PropValue $Policy 'active'
    if ($null -ne $active) {
        $optionalFields += "  active     = $($active.ToString().ToLower())"
    }
    
    # Numeric field
    $priority = Get-PropValue $Policy 'priority'
    if ($null -ne $priority) {
        $optionalFields += "  priority    = $priority"
    }
    
    # Apps field - list of strings (use resource references if mapping available)
    $appsRaw = Get-PropValue $Policy 'apps'
    if ($null -ne $appsRaw) {
        $apps = @($appsRaw)  # force array - ConvertFrom-Json unwraps single-element JSON arrays to a scalar
        if ($apps.Count -gt 0) {
            $appsFormattedList = @()
            foreach ($app in $apps) {
                if ($AppIdToResourceName.ContainsKey($app)) {
                    $resourceName = $AppIdToResourceName[$app]
                    $appsFormattedList += "citrixspa_application.$resourceName.id"
                }
                else {
                    $appsFormattedList += "`"$(ConvertTo-EscapedTerraformString $app)`""
                }
            }
            $appsFormatted = $appsFormattedList -join ', '
            $optionalFields += "  apps = [$appsFormatted]"
        }
        else {
            $optionalFields += "  apps = []"
        }
    }
    else {
        $optionalFields += "  apps = []"
    }
    
    # Conditions field
    $conditions = Get-PropValue $Policy 'conditions'
    if ($null -ne $conditions) {
        if (($conditions -is [hashtable] -and $conditions.Count -gt 0) -or ($conditions -is [PSCustomObject])) {
            $conditionsHcl = ConvertTo-HclDict $conditions
            $optionalFields += "  conditions = $conditionsHcl"
        }
        elseif ($conditions -is [array] -and $conditions.Count -gt 0) {
            $conditionsList = @()
            foreach ($condition in $conditions) {
                if ($condition -is [hashtable] -or $condition -is [PSCustomObject]) {
                    $conditionHcl = ConvertTo-HclDict $condition
                    $conditionsList += "    $conditionHcl"
                }
            }
            if ($conditionsList.Count -gt 0) {
                $conditionsContent = $conditionsList -join ",`n"
                $optionalFields += "  conditions = [`n$conditionsContent`n  ]"
            }
        }
    }
    
    # Actions field
    $actions = Get-PropValue $Policy 'actions'
    if ($null -ne $actions) {
        if (($actions -is [hashtable] -and $actions.Count -gt 0) -or ($actions -is [PSCustomObject])) {
            $actionsHcl = ConvertTo-HclDict $actions
            $optionalFields += "  actions = $actionsHcl"
        }
        elseif ($actions -is [array] -and $actions.Count -gt 0) {
            $actionsList = @()
            foreach ($action in $actions) {
                if ($action -is [hashtable] -or $action -is [PSCustomObject]) {
                    $actionHcl = ConvertTo-HclDict $action
                    $actionsList += "    $actionHcl"
                }
            }
            if ($actionsList.Count -gt 0) {
                $actionsContent = $actionsList -join ",`n"
                $optionalFields += "  actions = [`n$actionsContent`n  ]"
            }
        }
    }
    
    # Access rules field - complex nested structure
    $accessRules = Get-PropValue $Policy 'access_rules'

    # PowerShell JSON parsing returns single items as PSCustomObject instead of array
    # Wrap single objects in array for consistent processing
    if ($null -ne $accessRules -and $accessRules -is [PSCustomObject]) {
        $accessRules = @($accessRules)
    }
    
    if ($null -ne $accessRules -and $accessRules -is [array]) {
        if ($accessRules.Count -gt 0) {
            $accessRulesBlocks = @()
            foreach ($rule in $accessRules) {
                $ruleBlock = New-AccessRuleBlock -Rule $rule
                $accessRulesBlocks += $ruleBlock
            }
            $accessRulesContent = $accessRulesBlocks -join ",`n"
            $optionalFields += "  access_rules = [`n$accessRulesContent`n  ]"
        }
        else {
            $optionalFields += "  access_rules = []"
        }
    }
    
    # Build the resource block
    $optionalPart = ''
    if ($optionalFields.Count -gt 0) {
        $optionalPart = "`n" + ($optionalFields -join "`n")
    }
    
    $resource = Format-ResourceConfig -ResourceType 'access_policy' -Parameters @{
        safe_name = $safeName
        name = $policyName
        optional_fields = $optionalPart
    }
    
    return @($safeName, $resource)
}

function New-SecurityGroupResource {
    <#
    .SYNOPSIS
        Generate terraform resource block for citrixspa_security_group (without read-only fields)
    
    .DESCRIPTION
        This method handles different field types appropriately:
        - Retains empty strings (e.g., type = "")
        - Retains empty lists/maps when explicitly set to []/{} 
        - Excludes null/None values to let provider use defaults
    
    .PARAMETER Group
        The security group data from the API
    
    .PARAMETER AppIdToResourceName
        Optional mapping of application IDs to terraform resource names
        (e.g., @{"app-uuid-123" = "app_salesforce"})
        Used to replace hardcoded IDs with resource references
    #>
    param(
        [object]$Group,
        [hashtable]$AppIdToResourceName = @{}
    )
    
    # Helper function to get property value
    function Get-PropValue($obj, $propName, $default = $null) {
        if ($obj -is [PSCustomObject]) {
            $val = $obj.$propName
            if ($null -ne $val) { return $val }
        }
        elseif ($obj -is [hashtable]) {
            if ($obj.ContainsKey($propName)) { return $obj[$propName] }
        }
        return $default
    }
    
    $name = Get-PropValue $Group 'name' ''
    $safeName = Get-SafeTerraformName -Name $name -Prefix 'sg'
    
    # Required fields
    $nameAttr = ConvertTo-EscapedTerraformString (Get-PropValue $Group 'name' '')
    
    # Required app_ids field - use resource references if mapping available
    $appIds = Get-PropValue $Group 'app_ids' @()
    if ($appIds -and $appIds.Count -gt 0) {
        $appIdsList = @()
        foreach ($appId in $appIds) {
            if ($AppIdToResourceName.ContainsKey($appId)) {
                $resourceName = $AppIdToResourceName[$appId]
                $appIdsList += "citrixspa_application.$resourceName.id"
            }
            else {
                $appIdsList += "`"$(ConvertTo-EscapedTerraformString $appId)`""
            }
        }
        $appIdsStr = '[' + ($appIdsList -join ', ') + ']'
    }
    else {
        $appIdsStr = '[]'
    }
    
    # Required system configuration
    $system = Get-PropValue $Group 'system' @{}
    $systemDataIn = Get-PropValue $system 'data_in' 'disabled'
    $systemDataOut = Get-PropValue $system 'data_out' 'disabled'
    
    # Required unpublished app configuration
    $unpublishedApp = Get-PropValue $Group 'unpublished_app' @{}
    $unpublishedAppDataIn = Get-PropValue $unpublishedApp 'data_in' 'disabled'
    $unpublishedAppDataOut = Get-PropValue $unpublishedApp 'data_out' 'disabled'
    
    # Build the resource block
    $optionalPart = ''
    
    $resource = Format-ResourceConfig -ResourceType 'security_group' -Parameters @{
        safe_name = $safeName
        name = $nameAttr
        app_ids = $appIdsStr
        system_data_in = ConvertTo-EscapedTerraformString $systemDataIn
        system_data_out = ConvertTo-EscapedTerraformString $systemDataOut
        unpublished_app_data_in = ConvertTo-EscapedTerraformString $unpublishedAppDataIn
        unpublished_app_data_out = ConvertTo-EscapedTerraformString $unpublishedAppDataOut
        optional_fields = $optionalPart
    }
    
    return @($safeName, $resource)
}

function New-BrowserModeResource {
    <#
    .SYNOPSIS
        Generate terraform resource block for citrixspa_browser_mode (without read-only fields)
    #>
    param([string]$BrowserMode)
    
    $name = 'browser_mode'
    $safeName = Get-SafeTerraformName -Name $name -Prefix 'browser_mode'
    
    $resource = Format-ResourceConfig -ResourceType 'browser_mode' -Parameters @{
        safe_name = $safeName
        optional_fields = "  browser_mode = `"$(ConvertTo-EscapedTerraformString $BrowserMode)`""
    }
    
    return @($safeName, $resource)
}

function New-HybridConfigDataSource {
    <#
    .SYNOPSIS
        Generate terraform data source block for citrixspa_hybrid_config
    #>
    param([object]$HybridConfigData)
    
    # Helper function to get property value
    function Get-PropValue($obj, $propName, $default = $null) {
        if ($obj -is [PSCustomObject]) {
            $val = $obj.$propName
            if ($null -ne $val) { return $val }
        }
        elseif ($obj -is [hashtable]) {
            if ($obj.ContainsKey($propName)) { return $obj[$propName] }
        }
        return $default
    }
    
    $name = 'hybrid_config'
    $safeName = Get-SafeTerraformName -Name $name -Prefix 'hybrid_config'
    
    $firstTime = Get-PropValue $HybridConfigData 'first_time' 'unknown'
    $isHybrid = Get-PropValue $HybridConfigData 'is_hybrid' 'unknown'
    
    # Generate data source block (data sources are read-only, no configuration needed)
    $dataSource = @"
data "citrixspa_hybrid_config" "$safeName" {
  # This data source retrieves current hybrid configuration
  # first_time: $firstTime
  # is_hybrid: $isHybrid
}
"@
    
    return @($safeName, $dataSource)
}

function New-CertificateResource {
    <#
    .SYNOPSIS
        Generate terraform resource block for citrixspa_certificate (without read-only fields)
    #>
    param([object]$Certificate)
    
    # Helper function to get property value
    function Get-PropValue($obj, $propName, $default = $null) {
        if ($obj -is [PSCustomObject]) {
            $val = $obj.$propName
            if ($null -ne $val) { return $val }
        }
        elseif ($obj -is [hashtable]) {
            if ($obj.ContainsKey($propName)) { return $obj[$propName] }
        }
        return $default
    }
    
    $name = Get-PropValue $Certificate 'certificate_name' $Certificate
    $safeName = Get-SafeTerraformName -Name $name -Prefix 'cert'
    
    # Required fields
    $certName = ConvertTo-EscapedTerraformString (Get-PropValue $Certificate 'certificate_name' '')
    $certData = ConvertTo-EscapedTerraformString (Get-PropValue $Certificate 'certificate_data' '')
    
    $resource = Format-ResourceConfig -ResourceType 'certificate' -Parameters @{
        safe_name = $safeName
        name = $certName
        certificate = $certData
        optional_fields = ''
    }
    
    return @($safeName, $resource)
}

function New-RoutingDomainResource {
    <#
    .SYNOPSIS
        Generate terraform resource block for citrixspa_routing_domain (without read-only fields)
    
    .DESCRIPTION
        This method handles different field types appropriately:
        - Retains empty strings (e.g., comment = "")
        - Retains empty lists when explicitly set to []
        - Excludes null/None values to let provider use defaults
    #>
    param([object]$RoutingDomain)
    
    # Helper function to get property value
    function Get-PropValue($obj, $propName, $default = $null) {
        if ($obj -is [PSCustomObject]) {
            $val = $obj.$propName
            if ($null -ne $val) { return $val }
        }
        elseif ($obj -is [hashtable]) {
            if ($obj.ContainsKey($propName)) { return $obj[$propName] }
        }
        return $default
    }
    
    $name = Get-PropValue $RoutingDomain 'name' (Get-PropValue $RoutingDomain 'fqdn' 'routing_domain')
    $safeName = Get-SafeTerraformName -Name $name -Prefix 'routing_domain'
    
    # Required fields
    $fqdn = ConvertTo-EscapedTerraformString (Get-PropValue $RoutingDomain 'fqdn' '')
    $type = ConvertTo-EscapedTerraformString (Get-PropValue $RoutingDomain 'type' '')
    
    # Handle optional fields
    $optionalFields = @()
    
    # Optional string fields
    $stringFields = @(
        @('flag', 'flag'),
        @('app_type', 'app_type'),
        @('comment', 'comment')
    )
    foreach ($field in $stringFields) {
        $fieldVal = Get-PropValue $RoutingDomain $field[0]
        if ($null -ne $fieldVal) {
            $tfName = $field[1].PadRight(11)
            $optionalFields += "  $tfName = `"$(ConvertTo-EscapedTerraformString $fieldVal)`""
        }
    }
    
    # Boolean field
    $ipVal = Get-PropValue $RoutingDomain 'ip'
    if ($null -ne $ipVal) {
        $optionalFields += "  ip          = $($ipVal.ToString().ToLower())"
    }
    
    # Required list field - always include (default to empty list if not present or null)
    $locationIds = Get-PropValue $RoutingDomain 'location_ids'
    if ($null -eq $locationIds) {
        $locationIds = @()
    }
    # ConvertTo-LocationIdList matches ConvertTo-TerraformStringList byte-for-byte
    # when -ExtractLocals is off, and emits local.resource_locations.<k>.uuid when on.
    $optionalFields += "  location_ids = $(ConvertTo-LocationIdList $locationIds)"
    
    # Build the resource block
    $optionalPart = ''
    if ($optionalFields.Count -gt 0) {
        $optionalPart = "`n" + ($optionalFields -join "`n")
    }
    
    $resource = Format-ResourceConfig -ResourceType 'routing_domain' -Parameters @{
        safe_name = $safeName
        fqdn = $fqdn
        type = $type
        optional_fields = $optionalPart
    }
    
    return @($safeName, $resource)
}

function New-SessionPolicyRuleBlock {
    <#
    .SYNOPSIS
        Generate HCL for one rule inside the rule = [...] list of a citrixspa_session_policy resource
    #>
    param([object]$Rule)

    function Get-PropValue($obj, $propName, $default = $null) {
        if ($obj -is [PSCustomObject]) { $val = $obj.$propName; if ($null -ne $val) { return $val } }
        elseif ($obj -is [hashtable]) { if ($obj.ContainsKey($propName)) { return $obj[$propName] } }
        return $default
    }

    $ruleAttrs = @()

    $id = Get-PropValue $Rule 'id'
    if ($null -ne $id -and $id -ne '') {
        $ruleAttrs += "      id = `"$(ConvertTo-EscapedTerraformString $id)`""
    }

    $name = Get-PropValue $Rule 'name'
    if ($null -ne $name -and $name -ne '') {
        $ruleAttrs += "      name = `"$(ConvertTo-EscapedTerraformString $name)`""
    }

    $description = Get-PropValue $Rule 'description'
    if ($null -ne $description) {
        $ruleAttrs += "      description = `"$(ConvertTo-EscapedTerraformString $description)`""
    }

    $priority = Get-PropValue $Rule 'priority'
    if ($null -ne $priority) {
        $ruleAttrs += "      priority = $priority"
    }

    $active = Get-PropValue $Rule 'active'
    if ($null -ne $active) {
        $ruleAttrs += "      active = $($active.ToString().ToLower())"
    }

    # Actions block — only emit non-empty fields
    $actions = Get-PropValue $Rule 'actions'
    if ($null -ne $actions) {
        $actionFields = @()
        $routing = Get-PropValue $actions 'routing'
        if ($null -ne $routing -and $routing -ne '') {
            $actionFields += "        routing = `"$(ConvertTo-EscapedTerraformString $routing)`""
        }
        $disableSg = Get-PropValue $actions 'disable_security_groups'
        if ($null -ne $disableSg -and $disableSg -ne '') {
            $actionFields += "        disable_security_groups = `"$(ConvertTo-EscapedTerraformString $disableSg)`""
        }
        $localLan = Get-PropValue $actions 'local_lan_access'
        if ($null -ne $localLan -and $localLan -ne '') {
            $actionFields += "        local_lan_access = `"$(ConvertTo-EscapedTerraformString $localLan)`""
        }
        if ($actionFields.Count -gt 0) {
            $actionsContent = $actionFields -join "`n"
            $ruleAttrs += "      actions = {`n$actionsContent`n      }"
        }
    }

    # Condition blocks
    $conditions = Get-PropValue $Rule 'condition' @()
    if (-not $conditions) { $conditions = @() }
    $conditionsArray = @($conditions)
    if ($conditionsArray.Count -gt 0) {
        $conditionBlocks = @()
        foreach ($cond in $conditionsArray) {
            $condAttrs = @()

            $condType = Get-PropValue $cond 'type' ''
            $condAttrs += "          type = `"$(ConvertTo-EscapedTerraformString $condType)`""

            $operator = Get-PropValue $cond 'operator' ''
            $condAttrs += "          operator = `"$(ConvertTo-EscapedTerraformString $operator)`""

            # -ExtractLocals: resolved once here because values and metadata are
            # emitted at two separate points below and must agree. $null keeps both
            # literal. A non-null result implies metadata had entries, so the
            # metadata branch further down is guaranteed to fire.
            $condRefs = $null
            if ($condType -eq 'TYPE_USERGROUP') { $condRefs = Resolve-UserGroupRuleRefs $cond }

            $values = Get-PropValue $cond 'values' @()
            $valuesStr = if ($null -ne $condRefs) { $condRefs.Values } else { ConvertTo-TerraformStringList @($values) }
            $condAttrs += "          values = $valuesStr"

            $tagSource = Get-PropValue $cond 'tag_source'
            if ($null -eq $tagSource) { $tagSource = Get-PropValue $cond 'tagSource' }
            if ($null -ne $tagSource) {
                $condAttrs += "          tag_source = `"$(ConvertTo-EscapedTerraformString $tagSource)`""
            }

            $tagKey = Get-PropValue $cond 'tag_key'
            if ($null -eq $tagKey) { $tagKey = Get-PropValue $cond 'tagKey' }
            if ($null -ne $tagKey) {
                $condAttrs += "          tag_key = `"$(ConvertTo-EscapedTerraformString $tagKey)`""
            }

            $metadata = Get-PropValue $cond 'metadata'
            if ($null -ne $metadata) {
                # IDictionary, not [hashtable]: an [ordered]@{} is an
                # OrderedDictionary and fails an -is [hashtable] test.
                $hasEntries = ($metadata -is [PSCustomObject] -and ($metadata.PSObject.Properties | Measure-Object).Count -gt 0) -or
                              ($metadata -is [System.Collections.IDictionary] -and $metadata.Count -gt 0)
                if ($hasEntries) {
                    $metadataHcl = if ($null -ne $condRefs) { $condRefs.Metadata } else { ConvertTo-HclDict $metadata }
                    $condAttrs += "          metadata = $metadataHcl"
                }
            }

            $condContent = $condAttrs -join "`n"
            $conditionBlocks += "        {`n$condContent`n        }"
        }
        $conditionsContent = $conditionBlocks -join ",`n"
        $ruleAttrs += "      condition = [`n$conditionsContent`n      ]"
    }

    $ruleContent = $ruleAttrs -join "`n"
    return "    {`n$ruleContent`n    }"
}

function New-SessionPolicyResource {
    <#
    .SYNOPSIS
        Generate terraform resource block for citrixspa_session_policy (without read-only fields)
    #>
    param([object]$Policy)

    function Get-PropValue($obj, $propName, $default = $null) {
        if ($obj -is [PSCustomObject]) { $val = $obj.$propName; if ($null -ne $val) { return $val } }
        elseif ($obj -is [hashtable]) { if ($obj.ContainsKey($propName)) { return $obj[$propName] } }
        return $default
    }

    $name = Get-PropValue $Policy 'name' ''
    $safeName = Get-SafeTerraformName -Name $name -Prefix 'sp'

    $policyName = ConvertTo-EscapedTerraformString $name
    $active = Get-PropValue $Policy 'active' $false

    $lines = @()
    $lines += "resource `"citrixspa_session_policy`" `"$safeName`" {"
    $lines += "  name   = `"$policyName`""
    $lines += "  active = $($active.ToString().ToLower())"

    $description = Get-PropValue $Policy 'description'
    if ($null -ne $description) {
        $lines += "  description = `"$(ConvertTo-EscapedTerraformString $description)`""
    }

    $priority = Get-PropValue $Policy 'priority'
    if ($null -ne $priority -and [int]$priority -ne 0) {
        $lines += "  priority = $priority"
    }

    # Rules (Required field) — data source output uses 'generic_rules'
    $rules = Get-PropValue $Policy 'generic_rules' @()
    $rulesArray = @($rules)

    if ($rulesArray.Count -gt 0) {
        $ruleBlocks = @()
        foreach ($rule in $rulesArray) {
            $ruleBlocks += New-SessionPolicyRuleBlock -Rule $rule
        }
        $rulesContent = $ruleBlocks -join ",`n"
        $lines += "  generic_rules = [`n$rulesContent`n  ]"
    }
    else {
        $lines += "  generic_rules = []"
    }

    $lines += "}"
    $resource = ($lines -join "`n") + "`n"
    return @($safeName, $resource)
}

function Get-ResourceData {
    <#
    .SYNOPSIS
        Get resource data from memory (replaces the old JSON file approach)
    #>
    param([string]$DataKey)
    
    $data = $script:ResourceData[$DataKey]
    if (-not $data -or ($data -is [hashtable] -and $data.ContainsKey('error'))) {
        if ($script:VerboseMode) {
            Write-WarningMessage "No valid data available for $DataKey"
        }
        return $null
    }
    return $data
}

function Get-MemoryDataSummary {
    <#
    .SYNOPSIS
        Get summary of data stored in memory (for debugging/validation)
    #>
    
    $summary = @{}
    foreach ($key in $script:ResourceData.Keys) {
        $data = $script:ResourceData[$key]
        if ($data -and $data -is [hashtable]) {
            # Count items in the data based on expected structure
            switch ($key) {
                'applications' {
                    if ($data.ContainsKey('applications')) {
                        $summary[$key] = @($data['applications']).Count
                    } else { $summary[$key] = 0 }
                }
                'access_policies' {
                    if ($data.ContainsKey('access_policies')) {
                        $summary[$key] = @($data['access_policies']).Count
                    } else { $summary[$key] = 0 }
                }
                'security_groups' {
                    if ($data.ContainsKey('security_groups')) {
                        $summary[$key] = @($data['security_groups']).Count
                    } else { $summary[$key] = 0 }
                }
                'routing_domains' {
                    if ($data.ContainsKey('routing_domains')) {
                        $summary[$key] = @($data['routing_domains']).Count
                    } else { $summary[$key] = 0 }
                }
                'certificates' {
                    if ($data.ContainsKey('certificates')) {
                        $summary[$key] = @($data['certificates']).Count
                    } else { $summary[$key] = 0 }
                }
                'terminate_machine_access' {
                    if ($data.ContainsKey('machines')) {
                        $summary[$key] = @($data['machines']).Count
                    } else { $summary[$key] = 0 }
                }
                'terminate_user_access' {
                    if ($data.ContainsKey('users')) {
                        $summary[$key] = @($data['users']).Count
                    } else { $summary[$key] = 0 }
                }
                'session_policies' {
                    if ($data.ContainsKey('session_policies')) {
                        $summary[$key] = @($data['session_policies']).Count
                    } else { $summary[$key] = 0 }
                }
                { $_ -in @('browser_mode', 'hybrid_config') } {
                    $summary[$key] = if ($data) { 1 } else { 0 }
                }
                default {
                    $summary[$key] = if ($data) { $data.Count } else { 0 }
                }
            }
        }
        else {
            $summary[$key] = 0
        }
    }
    return $summary
}

function Confirm-GeneratedHclParses {
    <#
    .SYNOPSIS
        Format a generated file and use terraform fmt's exit code as a syntax gate

    .DESCRIPTION
        'terraform fmt <file>' rewrites formatting drift in place and still exits 0,
        so a non-zero exit does not mean "badly indented" — it means terraform could
        not parse the file, i.e. we emitted invalid HCL. That must fail the run:
        returning success there hands the user an unusable spa_resources.tf and the
        generation bug only surfaces at their next plan.

        A missing terraform is a different case and is not a failure. The file is
        still valid HCL, just unformatted, and the offline golden test normalises
        whitespace so it passes on a machine without terraform.

    .OUTPUTS
        $true when the file parses (or terraform is unavailable), $false when
        terraform rejected it.
    #>
    param([Parameter(Mandatory)][string]$Path)

    if (-not (Get-Command terraform -ErrorAction SilentlyContinue)) {
        Write-WarningMessage "terraform not found on PATH; skipping fmt (generated file is still valid HCL)"
        return $true
    }

    Push-Location (Split-Path -Parent $Path)
    try {
        $fmtResult = & terraform fmt $Path 2>&1
    }
    finally {
        Pop-Location
    }

    if ($LASTEXITCODE -eq 0) {
        Write-SuccessMessage "Terraform fmt completed successfully!"
        return $true
    }

    Write-ErrorMessage "Terraform fmt rejected $(Split-Path -Leaf $Path); it is not valid HCL: $fmtResult"
    return $false
}

function New-TerraformResources {
    <#
    .SYNOPSIS
        Generate complete terraform configuration and import blocks
    #>
    
    Write-Header "Generating Terraform Configuration"
    
    # Reset used names
    $script:UsedNames.Clear()
    $script:UsedLocalNames.Clear()

    # Pass 1 of -ExtractLocals: catalogue the values worth hoisting, before any
    # emitter runs. Left $null otherwise, which is every emitter's signal to keep
    # producing the literal output it always has.
    $script:SharedCatalog = $null
    if ($script:ExtractLocals) {
        $script:SharedCatalog = Build-SharedValueCatalog
        Write-Status "Shared values: $($script:SharedCatalog.Locations.Count) resource location(s), $($script:SharedCatalog.Identities.Count) user/group identity(ies)"
    }

    $resources = @()
    $resources += "# Complete spa_resources.tf with all required attributes"
    $resources += "# Generated by SPA Manager"
    $resources += "# Generated on $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
    $resources += ""

    # Pass 2 emits local.* references, so the locals block has to precede them.
    $resources += New-SharedValuesLocalsBlock -Catalog $script:SharedCatalog

    $importEntries = @()
    
    # Build mapping of application IDs to terraform resource names
    $appIdToResourceName = @{}
    
    # Generate routing domains and build FQDN->resource name mapping
    $routingDomainFqdnToResource = @{}
    
    # Helper function to get property value
    function Get-PropValue($obj, $propName, $default = $null) {
        if ($obj -is [PSCustomObject]) {
            $val = $obj.$propName
            if ($null -ne $val) { return $val }
        }
        elseif ($obj -is [hashtable]) {
            if ($obj.ContainsKey($propName)) { return $obj[$propName] }
        }
        return $default
    }
    
    $rdData = Get-ResourceData 'routing_domains'
    if ($rdData -and $rdData.ContainsKey('routing_domains')) {
        $resources += "# Routing Domains"
        foreach ($domain in $rdData['routing_domains']) {
            $result = New-RoutingDomainResource -RoutingDomain $domain
            $safeName = $result[0]
            $resource = $result[1]
            $resources += $resource
            $resources += ""
            
            # Build the FQDN mapping
            $fqdn = Get-PropValue $domain 'fqdn' ''
            if ($fqdn) {
                $routingDomainFqdnToResource[$fqdn] = $safeName
            }
            
            # Add import command
            $domainId = Get-PropValue $domain 'fqdn' (Get-PropValue $domain 'id' '')
            if ($domainId) {
                $importEntries += [pscustomobject]@{ Address = 'citrixspa_routing_domain.' + $safeName; Id = $domainId }
            }
            
            $script:ResourceCounts['routing_domains']++
        }
    }
    
    # Generate applications
    $appsData = Get-ResourceData 'applications'
    if ($appsData -and $appsData.ContainsKey('applications')) {
        $resources += "# Applications"
        foreach ($app in $appsData['applications']) {
            $result = New-ApplicationResource -App $app -RoutingDomainFqdnToResource $routingDomainFqdnToResource
            $safeName = $result[0]
            $resource = $result[1]
            $resources += $resource
            $resources += ""
            
            # Add import command
            $appId = Get-PropValue $app 'id' (Get-PropValue $app 'name' '')
            if ($appId) {
                $importEntries += [pscustomobject]@{ Address = 'citrixspa_application.' + $safeName; Id = $appId }
                $appIdToResourceName[$appId] = $safeName
            }
            
            $script:ResourceCounts['applications']++
        }
    }
    
    # Generate access policies
    $apData = Get-ResourceData 'access_policies'
    if ($apData -and $apData.ContainsKey('access_policies')) {
        $resources += "# Access Policies"
        foreach ($policy in $apData['access_policies']) {
            $result = New-AccessPolicyResource -Policy $policy -AppIdToResourceName $appIdToResourceName
            $safeName = $result[0]
            $resource = $result[1]
            $resources += $resource
            $resources += ""
            
            # Add import command
            $policyId = Get-PropValue $policy 'id' (Get-PropValue $policy 'name' '')
            if ($policyId) {
                $importEntries += [pscustomobject]@{ Address = 'citrixspa_access_policy.' + $safeName; Id = $policyId }
            }
            
            $script:ResourceCounts['access_policies']++
        }
    }
    
    # Generate session policies
    $spData = Get-ResourceData 'session_policies'
    if ($spData -and $spData.ContainsKey('session_policies')) {
        $resources += "# Session Policies"
        foreach ($policy in $spData['session_policies']) {
            $result = New-SessionPolicyResource -Policy $policy
            $safeName = $result[0]
            $resource = $result[1]
            $resources += $resource
            $resources += ""
            
            # Add import command
            $policyId = Get-PropValue $policy 'id' (Get-PropValue $policy 'name' '')
            if ($policyId) {
                $importEntries += [pscustomobject]@{ Address = 'citrixspa_session_policy.' + $safeName; Id = $policyId }
            }
            
            $script:ResourceCounts['session_policies']++
        }
    }
    
    # Generate security groups
    $sgData = Get-ResourceData 'security_groups'
    if ($sgData -and $sgData.ContainsKey('security_groups')) {
        $resources += "# Security Groups"
        foreach ($group in $sgData['security_groups']) {
            $result = New-SecurityGroupResource -Group $group -AppIdToResourceName $appIdToResourceName
            $safeName = $result[0]
            $resource = $result[1]
            $resources += $resource
            $resources += ""
            
            # Add import command
            $groupId = Get-PropValue $group 'id' (Get-PropValue $group 'name' '')
            if ($groupId) {
                $importEntries += [pscustomobject]@{ Address = 'citrixspa_security_group.' + $safeName; Id = $groupId }
            }
            
            $script:ResourceCounts['security_groups']++
        }
    }
    
    # Generate certificates
    $certData = Get-ResourceData 'certificates'
    if ($certData -and $certData.ContainsKey('certificates')) {
        $resources += "# Certificates"
        foreach ($cert in $certData['certificates']) {
            $result = New-CertificateResource -Certificate $cert
            $safeName = $result[0]
            $resource = $result[1]
            $resources += $resource
            $resources += ""
            
            # Add import command
            $certId = Get-PropValue $cert 'certificate_id' ''
            if ($certId) {
                $importEntries += [pscustomobject]@{ Address = 'citrixspa_certificate.' + $safeName; Id = $certId }
            }
            
            $script:ResourceCounts['certificates']++
        }
    }
    
    # Generate browser modes
    $browserModeData = Get-ResourceData 'browser_mode'
    if ($browserModeData -and $browserModeData.ContainsKey('browser_mode')) {
        $resources += "# Browser Modes"
        $browserMode = $browserModeData['browser_mode']
        $result = New-BrowserModeResource -BrowserMode $browserMode
        $safeName = $result[0]
        $resource = $result[1]
        $resources += $resource
        $resources += ""
        
        # Add import command
        $importEntries += [pscustomobject]@{ Address = 'citrixspa_browser_mode.' + $safeName; Id = 'browser_mode' }
        
        $script:ResourceCounts['browser_modes']++
    }
    
    # Generate hybrid config data source; only a queried result has keys, the
    # "never queried" placeholder is an empty hashtable and is not emitted
    $hybridConfigData = Get-ResourceData 'hybrid_config'
    if ($hybridConfigData -is [hashtable] -and $hybridConfigData.Count -gt 0) {
        $resources += "# Hybrid Configuration (Data Source)"
        $result = New-HybridConfigDataSource -HybridConfigData $hybridConfigData
        $safeName = $result[0]
        $dataSource = $result[1]
        $resources += $dataSource
        $resources += ""
        
        $script:ResourceCounts['hybrid_configs']++
    }
    
    # Generate terminate machine access
    $tmaData = Get-ResourceData 'terminate_machine_access'
    if ($tmaData) {
        if ($script:DebugMode) {
            Write-Status "Terminate machine access data structure: $($tmaData.Keys -join ', ')"
        }
        
        if ($tmaData.ContainsKey('machines') -and $tmaData['machines']) {
            $resources += "# Terminate Machine Access Resources"
            
            $i = 0
            foreach ($access in $tmaData['machines']) {
                $machineName = Get-PropValue $access 'name' (Get-PropValue $access 'account_name' "machine_$i")
                $machineId = Get-PropValue $access 'id' ''
                $safeName = Get-SafeTerraformName -Name "tma_$machineName" -Prefix 'tma'
                
                # Every field below lands inside "..." in the template, so it is
                # escaped here — the same convention the application, policy,
                # certificate and routing-domain emitters follow. duration is
                # numeric and unquoted, so it is not escaped.
                $resourceConfig = Format-ResourceConfig -ResourceType 'terminate_machine_access' -Parameters @{
                    safe_name = $safeName
                    account_name = ConvertTo-EscapedTerraformString (Get-PropValue $access 'account_name' '')
                    name = ConvertTo-EscapedTerraformString (Get-PropValue $access 'name' '')
                    dns_host_name = ConvertTo-EscapedTerraformString (Get-PropValue $access 'dns_host_name' '')
                    domain_name = ConvertTo-EscapedTerraformString (Get-PropValue $access 'domain_name' '')
                    object_id = ConvertTo-EscapedTerraformString (Get-PropValue $access 'object_id' '')
                    idp_type = ConvertTo-EscapedTerraformString (Get-PropValue $access 'idp_type' '')
                    duration = Get-PropValue $access 'duration' 0
                }
                
                $resources += $resourceConfig
                $resources += ""
                
                if ($machineId) {
                    $importEntries += [pscustomobject]@{ Address = 'citrixspa_terminate_machine_access.' + $safeName; Id = $machineId }
                }
                
                $script:ResourceCounts['terminate_machine_access']++
                $i++
            }
        }
    }
    
    # Generate terminate user access
    $tuaData = Get-ResourceData 'terminate_user_access'
    if ($tuaData) {
        if ($script:DebugMode) {
            Write-Status "Terminate user access data structure: $($tuaData.Keys -join ', ')"
        }
        
        if ($tuaData.ContainsKey('users') -and $tuaData['users']) {
            $resources += "# Terminate User Access Resources"
            
            $i = 0
            foreach ($access in $tuaData['users']) {
                $userEmail = Get-PropValue $access 'email' (Get-PropValue $access 'account_name' "user_$i")
                $userId = Get-PropValue $access 'id' ''
                $safeName = Get-SafeTerraformName -Name "tua_$userEmail" -Prefix 'tua'
                
                $resourceConfig = Format-ResourceConfig -ResourceType 'terminate_user_access' -Parameters @{
                    safe_name = $safeName
                    account_name = ConvertTo-EscapedTerraformString (Get-PropValue $access 'account_name' '')
                    email = ConvertTo-EscapedTerraformString (Get-PropValue $access 'email' '')
                    domain_name = ConvertTo-EscapedTerraformString (Get-PropValue $access 'domain_name' '')
                    object_id = ConvertTo-EscapedTerraformString (Get-PropValue $access 'object_id' '')
                    idp_type = ConvertTo-EscapedTerraformString (Get-PropValue $access 'idp_type' '')
                    duration = Get-PropValue $access 'duration' 0
                }
                
                $resources += $resourceConfig
                $resources += ""
                
                if ($userId) {
                    $importEntries += [pscustomobject]@{ Address = 'citrixspa_terminate_user_access.' + $safeName; Id = $userId }
                }
                
                $script:ResourceCounts['terminate_user_access']++
                $i++
            }
        }
    }
    
    # Write spa_resources.tf
    try {
        $spaResourcesPath = Get-GeneratedFilePath 'spa_resources.tf'
        Set-Content -Path $spaResourcesPath -Value ($resources -join "`n") -Encoding UTF8
        Write-SuccessMessage "Generated spa_resources.tf"
    }
    catch {
        Write-ErrorMessage "Error writing spa_resources.tf: $_"
        return $false
    }

    # Deliberately outside the write above: a formatter problem is not a write
    # failure. But a rejected file is still a failed generation — see the function.
    if (-not (Confirm-GeneratedHclParses -Path $spaResourcesPath)) {
        return $false
    }

    # Generate Terraform import blocks. Capture the result: left uncaptured it
    # joins this function's output, and @($false, $true) reads as success.
    $importsWritten = if ($importEntries.Count -gt 0) {
        New-TerraformImportBlocks -ImportEntries $importEntries
    }
    else {
        New-MinimalImportBlocks
    }
    return (Test-IsTrue $importsWritten)
}

function New-TerraformImportBlocks {
    <#
    .SYNOPSIS
        Generate Terraform import blocks instead of Python import script
    #>
    param([object[]]$ImportEntries)
    
    try {
        # Generate the import blocks
        $importBlocks = Format-ImportBlocks -ImportEntries $ImportEntries
        
        $timestamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
        $importContent = $script:IMPORT_BLOCKS_HEADER -f $timestamp, $importBlocks
        
        $importPath = Get-GeneratedFilePath 'imports.tf'
        Set-Content -Path $importPath -Value $importContent -Encoding UTF8
        if (-not (Confirm-GeneratedHclParses -Path $importPath)) {
            return $false
        }
        
        Write-SuccessMessage "Generated imports.tf (Terraform import blocks)"
        return $true
    }
    catch {
        Write-ErrorMessage "Error writing import blocks: $_"
        return $false
    }
}

function Format-ImportBlocks {
    <#
    .SYNOPSIS
        Format import entries as Terraform import blocks, escaping each id once
    #>
    param([object[]]$ImportEntries)
    
    $importBlocks = @()
    foreach ($entry in $ImportEntries) {
        $importBlocks += $script:IMPORT_BLOCK -f $entry.Address, (ConvertTo-EscapedTerraformString $entry.Id)
    }
    
    return ($importBlocks -join "`n`n")
}

function New-MinimalImportBlocks {
    <#
    .SYNOPSIS
        Generate a minimal import file when only data sources are found
    #>
    
    try {
        $tmaCount = $script:ResourceCounts['terminate_machine_access']
        $tuaCount = $script:ResourceCounts['terminate_user_access']
        
        # Build data sources list
        $dataSources = ""
        if ($tmaCount -gt 0) {
            $dataSources += "`n#   - citrixspa_terminate_machine_access.discovered ($tmaCount machines)"
        }
        if ($tuaCount -gt 0) {
            $dataSources += "`n#   - citrixspa_terminate_user_access.discovered ($tuaCount users)"
        }
        
        $timestamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
        $importContent = $script:MINIMAL_IMPORT_BLOCKS_HEADER -f $timestamp, $dataSources
        
        $importPath = Get-GeneratedFilePath 'imports.tf'
        Set-Content -Path $importPath -Value $importContent -Encoding UTF8
        
        Write-SuccessMessage "Generated imports.tf (data sources info)"
        return $true
    }
    catch {
        Write-ErrorMessage "Failed to generate import file: $_"
        return $false
    }
}

function Get-SummaryReport {
    <#
    .SYNOPSIS
        Generate summary report
    #>
    
    $totalResources = 0
    foreach ($key in $script:ResourceCounts.Keys) {
        $totalResources += $script:ResourceCounts[$key]
    }
    
    # Only exclude terminate user access from import count since it's data source only
    $importableResources = $totalResources
    
    $timestamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    
    $report = $script:SUMMARY_REPORT -f @(
        $timestamp,
        $script:ResourceCounts['applications'],
        $script:ResourceCounts['security_groups'],
        $script:ResourceCounts['access_policies'],
        $script:ResourceCounts['certificates'],
        $script:ResourceCounts['browser_modes'],
        $script:ResourceCounts['routing_domains'],
        $script:ResourceCounts['hybrid_configs'],
        $script:ResourceCounts['terminate_machine_access'],
        $script:ResourceCounts['terminate_user_access'],
        $script:ResourceCounts['session_policies'],
        $totalResources,
        $importableResources,
        $script:UsedNames.Count
    )
    
    return $report
}

function Remove-TempFiles {
    <#
    .SYNOPSIS
        Clean up temporary files and generated configurations ($false if it could not run safely)

    .DESCRIPTION
        Holds the WorkDir lock throughout, so it never deletes files under a
        running -List. A half-published -List is rolled back first: for a named
        workspace its previous state exists only in the .spa-output-* directory.
    #>
    
    Write-Header "Cleaning Up Temporary Files and Generated Configurations"
    if (-not (Enter-WorkDirLock)) { return $false }
    try { return (Remove-TempFilesLocked) }
    finally { Exit-WorkDirLock }
}

function Remove-TempFilesLocked {
    # A rollback that did not finish keeps its journal and copies; cleaning
    # now would delete what it has restored so far, so stop and leave it all
    if (-not (Test-IsTrue (Restore-InterruptedPublish))) {
        Write-ErrorMessage "-Clean stopped: an interrupted -List could not be fully restored; nothing was deleted"
        return $false
    }
    
    # Temporary file patterns to remove
    $tempPatterns = @(
        'temp_*.tf',
        'terraform.tfstate*',
        '.terraform.lock.hcl',
        '.terraform.tfstate.lock.info',
        'tfplan',
        'test_plan',
        'debug*.log'
    )
    
    # Generated files to remove
    $generatedFiles = @(
        'management_summary.md',
        'provider.tf',
        'terraform-config-out',
        'spa_resources.tf',
        'imports.tf'
    )
    
    $removedCount = 0
    
    # Remove temporary files by pattern
    foreach ($pattern in $tempPatterns) {
        $matchingFiles = Get-ChildItem -Path $script:WorkDir -Filter $pattern -ErrorAction SilentlyContinue
        foreach ($file in $matchingFiles) {
            try {
                Remove-Item -Path $file.FullName -Force -ErrorAction Stop
                $removedCount++
                Write-Status "Removed temporary file: $($file.Name)"
            }
            catch {
                Write-WarningMessage "Could not remove $($file.FullName): $_"
            }
        }
    }
    
    # Remove generated files
    foreach ($filename in $generatedFiles) {
        $filePath = Join-Path $script:WorkDir $filename
        if (Test-Path $filePath) {
            try {
                Remove-Item -Path $filePath -Force -ErrorAction Stop
                $removedCount++
                Write-Status "Removed generated file: $filename"
            }
            catch {
                Write-WarningMessage "Could not remove $filename`: $_"
            }
        }
    }
    
    # Scratch directories of a killed -List (only marked ones: a publish that
    # could not be restored keeps its previous* copies)
    Remove-StaleToolDirs

    # Remove .terraform directory
    $terraformDir = Join-Path $script:WorkDir '.terraform'
    if (Test-Path $terraformDir) {
        try {
            Remove-Item -Path $terraformDir -Recurse -Force -ErrorAction Stop
            $removedCount++
            Write-Status "Removed .terraform directory"
        }
        catch {
            Write-WarningMessage "Could not remove .terraform directory: $_"
        }
    }
    
    if ($removedCount -gt 0) {
        Write-SuccessMessage "Successfully removed $removedCount files/directories"
    }
    else {
        Write-Status "No files to clean up"
    }
    return $true
}

# =============================================================================
# TEST FUNCTIONS
# =============================================================================

function Invoke-Tests {
    <#
    .SYNOPSIS
        Run basic functionality tests
    #>
    
    Write-Header "Running Basic Functionality Tests"
    
    $tests = @(
        @{ Name = 'PowerShell version'; Test = { $PSVersionTable.PSVersion.Major -ge 7 } },
        @{ Name = 'Work directory exists'; Test = { Test-Path $script:WorkDir } },
        @{ Name = 'Can create temp file'; Test = { Test-FileCreation } },
        @{ Name = 'JSON parsing'; Test = { Test-JsonParsing } },
        @{ Name = 'Terraform name sanitization'; Test = { Test-NameSanitization } },
        @{ Name = 'Tenant strings survive HCL escaping'; Test = { Test-TerraformStringEscaping } },
        @{ Name = 'Map keys differing only in case both survive'; Test = { Test-HclMapKeyCaseSensitivity } },
        @{ Name = 'Shared value catalogue (-ExtractLocals)'; Test = { Test-SharedValueCatalog } },
        @{ Name = 'User/group reference extraction (-ExtractLocals)'; Test = { Test-UserGroupRefExtraction } },
        @{ Name = 'Generated output matches golden files'; Test = { Test-SharedValuesGoldenFile } },
        @{ Name = 'Invalid generated HCL fails the run'; Test = { Test-GeneratedHclSyntaxGate } },
        @{ Name = 'Import ids are HCL-escaped and round-trip'; Test = { Test-ImportBlockEscaping } },
        @{ Name = 'Single-item data-source ids are HCL-escaped'; Test = { Test-DataSourceConfigEscaping } },
        @{ Name = 'A rejected imports.tf publishes nothing'; Test = { Test-RejectedImportsTfPublishesNothing } },
        @{ Name = 'Discovery runs isolated from WorkDir, one query per enabled type'; Test = { Test-DiscoveryRunsIsolated } },
        @{ Name = 'Each query stores its own output'; Test = { Test-QueryReadsItsOwnOutput } },
        @{ Name = 'Enhanced mode uses single-item queries'; Test = { Test-EnhancedModeUsesItemQueries } },
        @{ Name = '-List drops tfplan and the active workspace state only'; Test = { Test-ListReplacesStalePlanAndState } },
        @{ Name = 'Failed, partial or empty discovery fails and writes nothing'; Test = { Test-FailedDiscoveryWritesNothing } },
        @{ Name = 'Failed generation publishes nothing'; Test = { Test-FailedGenerationWritesNothing } },
        @{ Name = 'Undeletable old state fails -List'; Test = { Test-UndeletableStateFailsList } },
        @{ Name = 'Publishing is all or nothing'; Test = { Test-PublishIsAllOrNothing } },
        @{ Name = 'An interrupted publish is kept and rolled back'; Test = { Test-InterruptedPublishIsRestored } },
        @{ Name = 'A concurrent -List is refused'; Test = { Test-ConcurrentListRefused } },
        @{ Name = 'A committed publish is never replayed'; Test = { Test-CommittedPublishIsNotReplayed } },
        @{ Name = 'A rollback with a missing copy fails'; Test = { Test-RestoreWithMissingCopyFails } },
        @{ Name = '-Clean restores an interrupted publish'; Test = { Test-CleanRestoresInterruptedPublish } },
        @{ Name = '-Clean is refused during a run'; Test = { Test-CleanRefusedWhileLocked } },
        @{ Name = 'A failed rollback can be run again'; Test = { Test-RollbackCanBeRetried } },
        @{ Name = '-Clean deletes nothing after a failed rollback'; Test = { Test-CleanStopsOnFailedRollback } },
        @{ Name = '-Plan / -Apply are refused during a run'; Test = { Test-PlanRefusedWhileLocked } },
        @{ Name = 'No enabled type fails before setup'; Test = { Test-NoTypeEnabledSkipsSetup } },
        @{ Name = 'Discovery honours WorkDir var-file order and CLI paths'; Test = { Test-DiscoveryHonoursWorkDirSettings } },
        @{ Name = 'Hybrid config emitted only for a queried result'; Test = { Test-HybridConfigGated } }
    )
    
    $passed = 0
    foreach ($testCase in $tests) {
        try {
            $result = & $testCase.Test
            if ($result) {
                Write-Status "✓ $($testCase.Name)"
                $passed++
            }
            else {
                Write-ErrorMessage "✗ $($testCase.Name)"
            }
        }
        catch {
            Write-ErrorMessage "✗ $($testCase.Name): $_"
        }
    }
    
    $success = $passed -eq $tests.Count
    if ($success) {
        Write-SuccessMessage "All $($tests.Count) tests passed!"
    }
    else {
        Write-ErrorMessage "Only $passed/$($tests.Count) tests passed"
    }
    
    return $success
}

function Test-FileCreation {
    <#
    .SYNOPSIS
        Test file creation capability
    #>
    
    $testFile = Join-Path $script:WorkDir 'test_temp_file.tmp'
    try {
        Set-Content -Path $testFile -Value 'test' -Encoding UTF8
        Remove-Item -Path $testFile -Force
        return $true
    }
    catch {
        return $false
    }
}

function Test-JsonParsing {
    <#
    .SYNOPSIS
        Test JSON parsing capability
    #>
    
    try {
        $testData = '{"test": "value"}'
        $parsed = $testData | ConvertFrom-Json -Depth 100
        return ($parsed.test -eq 'value')
    }
    catch {
        return $false
    }
}

function Test-NameSanitization {
    <#
    .SYNOPSIS
        Test terraform name sanitization
    #>
    
    try {
        # Reset used names for test
        $savedNames = $script:UsedNames.Clone()
        $script:UsedNames = @{}
        
        $testNames = @('test app', '123app', 'app-with-dashes', 'app.with.dots')
        foreach ($name in $testNames) {
            $safeName = Get-SafeTerraformName -Name $name
            # Check if name matches valid terraform identifier pattern
            if ($safeName -notmatch '^[a-zA-Z_][a-zA-Z0-9_]*$') {
                # Restore used names
                $script:UsedNames = $savedNames
                return $false
            }
        }
        
        # Restore used names
        $script:UsedNames = $savedNames
        return $true
    }
    catch {
        return $false
    }
}

function Test-HclMapKeyCaseSensitivity {
    <#
    .SYNOPSIS
        Two map keys differing only in case must both survive emission

    .DESCRIPTION
        `ConvertTo-HclDict` / `ConvertTo-HclMap` copy their input into a local
        dictionary before emitting it. That destination used to be `[ordered]@{}`,
        which is case-INSENSITIVE: given a case-sensitive source holding
        "Sales Team" and "SALES TEAM", the second assignment overwrote the first,
        so one metadata entry vanished from the generated config and the survivor
        carried the wrong value.

        The golden fixture cannot reach this. Every API payload is parsed with a
        plain ConvertFrom-Json, which REFUSES a JSON object whose keys differ only
        in case, and a plain @{} cannot hold such a pair either — so only an
        Ordinal dictionary gets both keys this far, and only this direct test
        exercises that. Directory display names are case-bearing data we have to
        round-trip exactly, hence the check.
    #>

    $source = New-OrdinalOrderedDictionary
    $source['Sales Team'] = 'OID:/azuread/aaaaaaaa-0000-0000-0000-00000000000a'
    $source['SALES TEAM'] = 'OID:/azuread/bbbbbbbb-0000-0000-0000-00000000000b'

    foreach ($case in @(
            @{ What = 'ConvertTo-HclDict'; Emitted = (ConvertTo-HclDict $source) },
            @{ What = 'ConvertTo-HclMap'; Emitted = (ConvertTo-HclMap $source) }
        )) {
        foreach ($key in @($source.Keys)) {
            # -cmatch: a case-insensitive search would find "SALES TEAM" when
            # only "Sales Team" was emitted, which is the very bug under test.
            if ($case.Emitted -cnotmatch [regex]::Escape($key)) {
                Write-ErrorMessage "$($case.What) dropped the case-sensitive key '$key': $($case.Emitted)"
                return $false
            }
            if ($case.Emitted -cnotmatch [regex]::Escape($source[$key])) {
                Write-ErrorMessage "$($case.What) dropped the value for '$key': $($case.Emitted)"
                return $false
            }
        }
    }

    return $true
}

function Test-TerraformStringEscaping {
    <#
    .SYNOPSIS
        A tenant string must come back out of terraform byte-for-byte

    .DESCRIPTION
        The escaper is the only thing standing between arbitrary tenant text and
        generated HCL. Quotes and backslashes have always been handled; `${` and
        `%{` were not, and they are the dangerous pair, because an unescaped one
        is still VALID HCL — terraform fmt exits 0, the syntax gate says nothing,
        and terraform quietly evaluates the template at plan time instead of
        treating it as text.

        Asserting the escaped form is not enough on its own: it would pass just
        as happily if the escape were wrong in a way HCL does not accept. So when
        terraform is available this round-trips the value through a real
        `terraform console` and requires the original string back.
    #>

    $original = 'Sales ${1 + 1} Team %{if true}X%{endif} "quoted" back\slash'
    $escaped = ConvertTo-EscapedTerraformString $original

    foreach ($pair in @(
            @{ Needle = '$${'; What = 'interpolation sigil' },
            @{ Needle = '%%{'; What = 'directive sigil' },
            @{ Needle = '\"'; What = 'quote' },
            @{ Needle = '\\'; What = 'backslash' }
        )) {
        if (-not $escaped.Contains($pair.Needle)) {
            Write-ErrorMessage "Escaped string is missing the $($pair.What) escape: $escaped"
            return $false
        }
    }

    # Testing the helper in isolation is not enough: the bug that matters is a
    # SINK that forgets to call it. The fixture carries `${` and `%{` on rules
    # that deliberately fall through to literal emission, so scan both generated
    # modes for a sigil that came out unescaped. The generator never emits
    # Terraform template syntax of its own, so any bare `${`/`%{` in the output
    # is tenant text that escaped un-neutralised.
    foreach ($withLocals in @($false, $true)) {
        $generated = Invoke-SharedValuesGeneration -WithExtractLocals:$withLocals
        $mode = if ($withLocals) { '-ExtractLocals' } else { 'literal' }
        foreach ($m in [regex]::Matches($generated, '(?<!\$)\$\{|(?<!%)%\{')) {
            $line = ($generated.Substring(0, $m.Index) -split "`n")[-1]
            Write-ErrorMessage "Unescaped template sigil in $mode output: $($line.Trim())"
            return $false
        }
    }

    if (-not (Get-Command terraform -ErrorAction SilentlyContinue)) {
        Write-Status "terraform not on PATH; skipping the escaping round-trip"
        return $true
    }

    $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) "spa-escape-test-$([guid]::NewGuid())"
    New-Item -ItemType Directory -Path $tempDir -Force | Out-Null

    try {
        Set-Content -Path (Join-Path $tempDir 'main.tf') -Value "locals {`n  v = `"$escaped`"`n}" -Encoding UTF8

        Push-Location $tempDir
        try {
            $roundTripped = 'local.v' | & terraform console 2>&1
        }
        finally {
            Pop-Location
        }

        if ($LASTEXITCODE -ne 0) {
            Write-ErrorMessage "terraform rejected the escaped string: $roundTripped"
            return $false
        }

        # terraform console echoes the value as an HCL string literal, so the
        # quotes and backslash come back escaped; compare against that form.
        $expected = '"' + ($original -replace '\\', '\\' -replace '"', '\"') + '"'
        $actual = ($roundTripped | Select-Object -Last 1).Trim()
        if ($actual -cne $expected) {
            Write-ErrorMessage "Escaping is not round-trip safe.`n    expected $expected`n    actual   $actual"
            return $false
        }

        return $true
    }
    catch {
        Write-ErrorMessage "Test-TerraformStringEscaping: $_"
        return $false
    }
    finally {
        Remove-Item -Path $tempDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Test-GeneratedHclSyntaxGate {
    <#
    .SYNOPSIS
        terraform fmt must pass a merely unformatted file and reject an unparseable one

    .DESCRIPTION
        The whole point of gating generation on fmt's exit code is that the two
        cases are distinguishable. If fmt ever started failing on formatting drift,
        this gate would turn every run into a false failure; if it ever stopped
        failing on a parse error, the gate would be dead code. Pin both directions.
    #>

    if (-not (Get-Command terraform -ErrorAction SilentlyContinue)) {
        Write-Status "terraform not on PATH; skipping HCL syntax gate test"
        return $true
    }

    $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) "spa-hclgate-test-$([guid]::NewGuid())"
    New-Item -ItemType Directory -Path $tempDir -Force | Out-Null

    try {
        # Valid HCL, badly indented: fmt rewrites it in place and exits 0.
        $unformatted = Join-Path $tempDir 'unformatted.tf'
        Set-Content -Path $unformatted -Value "resource `"a`" `"b`" {`n        x=1`n}" -Encoding UTF8
        if (-not (Confirm-GeneratedHclParses -Path $unformatted)) {
            Write-ErrorMessage "Formatting drift must not fail generation"
            return $false
        }

        # Unparseable: fmt exits non-zero, and generation must not report success.
        # 6>$null swallows the expected [ERROR] line so a passing suite stays green
        # on screen (Write-Host goes to the information stream in PowerShell 7).
        $broken = Join-Path $tempDir 'broken.tf'
        Set-Content -Path $broken -Value "resource `"a`" `"b`" {`n  x =`n}" -Encoding UTF8
        if (Confirm-GeneratedHclParses -Path $broken 6>$null) {
            Write-ErrorMessage "Invalid HCL was accepted; generation would return success with an unusable file"
            return $false
        }

        return $true
    }
    catch {
        Write-ErrorMessage "Test-GeneratedHclSyntaxGate: $_"
        return $false
    }
    finally {
        Remove-Item -Path $tempDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Test-HclStringLiteralRoundTrip {
    <#
    .SYNOPSIS
        Round-trip escaped HCL string bodies through terraform console
    #>
    param([string[]]$Literals, [string[]]$Originals)

    if (-not (Get-Command terraform -ErrorAction SilentlyContinue)) {
        if ($env:SPA_REQUIRE_TERRAFORM -eq '1') {
            Write-ErrorMessage "terraform not on PATH but SPA_REQUIRE_TERRAFORM=1; the HCL literal round-trip cannot run"
            return $false
        }
        Write-WarningMessage "terraform not on PATH; skipping the HCL literal round-trip"
        return $true
    }

    $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) "spa-literal-test-$([guid]::NewGuid())"
    New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
    $ok = $true
    try {
        Push-Location $tempDir
        try {
            for ($i = 0; $i -lt $Literals.Count; $i++) {
                Set-Content -LiteralPath 'main.tf' -Value "locals {`n  v = `"$($Literals[$i])`"`n}" -Encoding UTF8
                $result = 'local.v' | & terraform console 2>&1
                if ($LASTEXITCODE -ne 0) {
                    Write-ErrorMessage "terraform rejected the literal for [$($Originals[$i])]: $($Literals[$i])"
                    $ok = $false
                    continue
                }
                $expected = '"' + ($Originals[$i] -replace '\\', '\\' -replace '"', '\"') + '"'
                $actual = ($result | Select-Object -Last 1).ToString().Trim()
                if ($actual -cne $expected) {
                    Write-ErrorMessage "Literal is not round-trip safe.`n    expected $expected`n    actual   $actual"
                    $ok = $false
                }
            }
        }
        finally {
            Pop-Location
        }
        return $ok
    }
    catch {
        Write-ErrorMessage "Test-HclStringLiteralRoundTrip: $_"
        return $false
    }
    finally {
        Remove-Item -Path $tempDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Test-ImportBlockEscaping {
    <#
    .SYNOPSIS
        Tenant ids written to imports.tf must be HCL-escaped and survive intact
    #>
    $rdFqdn = 'rd-${upper("x")}.example.com'
    $userIds = @(
        'id-%{if true}x%{endif}', 'id-mid"quote', 'id-trailing"', "id-trailing'",
        "'id-leading", 'id-back\slash', 'id-$${pre}', 'id-benign-1'
    )
    $users = @()
    for ($i = 0; $i -lt $userIds.Count; $i++) {
        $users += @{ id = $userIds[$i]; email = "u$($i)@example.com" }
    }
    $dataset = Get-SharedValuesTestDataset
    $certs = @(@{ certificate_id = 'cert-0001'; certificate_name = 'Golden Cert'; certificate_data = 'x' })
    $domains = @($dataset['routing_domains']['routing_domains']) +
    @(@{ fqdn = $rdFqdn; name = 'hostile_rd'; type = 'TYPE_DOMAIN'; location_ids = @() })

    try {
        $content = Invoke-SharedValuesGeneration -OutputFile 'imports.tf' -ExtraData @{
            routing_domains       = @{ routing_domains = $domains }
            terminate_user_access = @{ users = $users }
            certificates          = @{ certificates = $certs }
        }
    }
    catch {
        Write-ErrorMessage "Test-ImportBlockEscaping: $_"
        return $false
    }

    $ok = $true
    foreach ($m in [regex]::Matches($content, '(?<!\$)\$\{|(?<!%)%\{')) {
        $line = ($content.Substring(0, $m.Index) -split "`n")[-1]
        Write-ErrorMessage "Unescaped template sigil in imports.tf: $($line.Trim())"
        $ok = $false
    }

    $benign = "import {`n  to = citrixspa_terminate_user_access.tua_u7_example_com`n  id = `"id-benign-1`"`n}"
    if (-not $content.Replace("`r`n", "`n").Contains($benign)) {
        Write-ErrorMessage "Benign import block is not byte-identical to the expected form"
        $ok = $false
    }

    $literals = @{}
    foreach ($m in [regex]::Matches($content, '(?m)^  to = (\S+)\r?\n  id = "(.*)"\r?$')) {
        $literals[$m.Groups[1].Value] = $m.Groups[2].Value
    }
    $siteIds = [ordered]@{
        citrixspa_application             = @($dataset['applications']['applications'] | ForEach-Object { $_.id })
        citrixspa_access_policy           = @($dataset['access_policies']['access_policies'] | ForEach-Object { $_.id })
        citrixspa_session_policy          = @($dataset['session_policies']['session_policies'] | ForEach-Object { $_.id })
        citrixspa_security_group          = @($dataset['security_groups']['security_groups'] | ForEach-Object { $_.id })
        citrixspa_certificate             = @('cert-0001')
        citrixspa_browser_mode            = @('browser_mode')
        citrixspa_terminate_machine_access = @($dataset['terminate_machine_access']['machines'] | ForEach-Object { $_.id })
    }
    foreach ($type in $siteIds.Keys) {
        $actualIds = @($literals.Keys | Where-Object { $_.StartsWith("$type.") } | ForEach-Object { $literals[$_] } | Sort-Object)
        $expectedIds = @($siteIds[$type] | Sort-Object)
        if ($actualIds.Count -ne $expectedIds.Count -or (Compare-Object $actualIds $expectedIds -CaseSensitive)) {
            Write-ErrorMessage "imports.tf ids for $type differ.`n    expected $($expectedIds -join ', ')`n    actual   $($actualIds -join ', ')"
            $ok = $false
        }
    }
    $addresses = @('citrixspa_routing_domain.hostile_rd')
    $originals = @($rdFqdn)
    for ($i = 0; $i -lt $userIds.Count; $i++) {
        $addresses += "citrixspa_terminate_user_access.tua_u$($i)_example_com"
        $originals += $userIds[$i]
    }
    $found = @()
    $foundOriginals = @()
    for ($i = 0; $i -lt $addresses.Count; $i++) {
        if (-not $literals.ContainsKey($addresses[$i])) {
            Write-ErrorMessage "imports.tf has no complete import block for $($addresses[$i])"
            $ok = $false
            continue
        }
        $found += $literals[$addresses[$i]]
        $foundOriginals += $originals[$i]
    }
    return (Test-HclStringLiteralRoundTrip -Literals $found -Originals $foundOriginals) -and $ok
}

function Test-DataSourceConfigEscaping {
    <#
    .SYNOPSIS
        Single-item lookup ids must be HCL-escaped and survive intact
    #>
    $payloads = @(
        'rd-${upper("x")}.example.com', 'id-%{if true}x%{endif}', 'id-mid"quote', 'id-trailing"',
        "id-trailing'", "'id-leading", 'id-back\slash', 'id-$${pre}'
    )
    $cases = @(
        @{ Type = 'application'; Key = 'item_id' }, @{ Type = 'access_policy'; Key = 'item_id' },
        @{ Type = 'security_group'; Key = 'item_id' }, @{ Type = 'session_policy'; Key = 'item_id' },
        @{ Type = 'routing_domain'; Key = 'item_fqdn' }
    )
    $ok = $true
    $found = @()
    $foundOriginals = @()
    foreach ($case in $cases) {
        foreach ($payload in $payloads) {
            $config = Format-DataSourceConfig -DataSourceType $case.Type -Parameters @{ $case.Key = $payload }
            if ($config -match '(?<!\$)\$\{|(?<!%)%\{') {
                Write-ErrorMessage "Unescaped template sigil in $($case.Type) lookup config for [$payload]"
                $ok = $false
            }
            $m = [regex]::Match($config, '(?m)^\s*(?:id|fqdn) = "(.*)"\s*$')
            if (-not $m.Success) {
                Write-ErrorMessage "No id literal found in $($case.Type) lookup config"
                $ok = $false
                continue
            }
            $found += $m.Groups[1].Value
            $foundOriginals += $payload
        }
    }

    $benign = Format-DataSourceConfig -DataSourceType 'application' -Parameters @{ item_id = 'id-benign-1' }
    if ($benign -cne ($script:DATA_SOURCE_APPLICATION -f 'id-benign-1')) {
        Write-ErrorMessage "Benign lookup config is not byte-identical to the template"
        $ok = $false
    }
    return (Test-HclStringLiteralRoundTrip -Literals $found -Originals $foundOriginals) -and $ok
}

# -----------------------------------------------------------------------------
# -ExtractLocals tests
#
# These run entirely offline against testdata/shared-values-dataset.json — no
# credentials, no tenant, no network. They are the gate that proves the flag
# collapses what it should and leaves alone what it must not; the e2e round-trip
# only proves Terraform tolerates the result.
#
# Regenerate the golden files after an intentional output change:
#     SPA_UPDATE_GOLDEN=1 pwsh ./spa_manager.ps1 -Test
# and review the diff before committing it.
# -----------------------------------------------------------------------------

function Get-SharedValuesTestDataset {
    <#
    .SYNOPSIS
        Load the synthetic resource dataset used by the -ExtractLocals tests

    .DESCRIPTION
        Reproduces the exact shape a live run produces: $script:ResourceData is a
        hashtable of hashtables, but the resource objects inside are PSCustomObject
        (plain ConvertFrom-Json, no -AsHashtable). The distinction matters — the
        emitters branch on `-is [PSCustomObject]` in several places, so a dataset
        built entirely from hashtables would silently exercise different code.
    #>

    $path = Join-Path $PSScriptRoot 'testdata/shared-values-dataset.json'
    if (-not (Test-Path $path)) {
        throw "Test dataset not found: $path"
    }

    $raw = Get-Content -Path $path -Raw | ConvertFrom-Json
    $data = @{}
    foreach ($prop in $raw.PSObject.Properties) {
        # `_comment` documents the fixture; it is not resource data.
        if ($prop.Name -eq '_comment') { continue }
        $inner = @{}
        foreach ($innerProp in $prop.Value.PSObject.Properties) {
            $inner[$innerProp.Name] = @($innerProp.Value)
        }
        $data[$prop.Name] = $inner
    }
    return $data
}

function ConvertTo-NormalizedHcl {
    <#
    .SYNOPSIS
        Reduce generated HCL to the parts the golden comparison cares about

    .DESCRIPTION
        Drops the generation timestamp and blank lines, then flattens the
        whitespace `terraform fmt` owns: indentation, `=` alignment, and the
        space it inserts after a comma inside a single-line collection
        (`["a","b"]` -> `["a", "b"]`). With all three normalised the comparison
        gives the same verdict whether or not terraform is installed on the
        machine running the test — the release workflow has pwsh but no
        terraform, so a fmt-sensitive comparison would fail the release gate.

        Normalisation is applied only OUTSIDE double-quoted spans. Whitespace and
        commas inside a string are data — a token list that gained a space after
        its comma is a real defect and must still fail the diff.
    #>
    param([string]$Content)

    $lines = @()
    foreach ($line in ($Content -split "`r?`n")) {
        if ($line -match '^\s*# Generated on ') { continue }

        $rebuilt = ''
        # The capture group makes Split emit the quoted spans as elements too, so
        # the line can be reassembled with only the unquoted spans rewritten.
        foreach ($span in [regex]::Split($line, '("(?:[^"\\]|\\.)*")')) {
            if ($span.StartsWith('"')) { $rebuilt += $span; continue }
            $rebuilt += (($span -replace '\s+', ' ') -replace '\s*,\s*', ', ')
        }

        $trimmed = $rebuilt.Trim()
        if ([string]::IsNullOrEmpty($trimmed)) { continue }
        $lines += $trimmed
    }
    return ($lines -join "`n")
}

function Invoke-SharedValuesGeneration {
    <#
    .SYNOPSIS
        Generate spa_resources.tf from the test dataset in a throwaway directory

    .DESCRIPTION
        Swaps every piece of global state New-TerraformResources touches, runs it,
        reads the result back and restores the original state — so the test leaves
        no trace on a real run.
    #>
    param(
        [switch]$WithExtractLocals,
        [hashtable]$ExtraData = @{},
        [string]$OutputFile = 'spa_resources.tf'
    )

    $savedData = $script:ResourceData
    $savedWorkDir = $script:WorkDir
    $savedNames = $script:UsedNames
    $savedLocalNames = $script:UsedLocalNames
    $savedCatalog = $script:SharedCatalog
    $savedExtract = $script:ExtractLocals
    $savedCounts = $script:ResourceCounts
    $savedOutputDir = $script:OutputDir

    $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) "spa-locals-test-$([guid]::NewGuid())"
    New-Item -ItemType Directory -Path $tempDir -Force | Out-Null

    try {
        $script:ResourceData = Get-SharedValuesTestDataset
        foreach ($key in $ExtraData.Keys) { $script:ResourceData[$key] = $ExtraData[$key] }
        $script:WorkDir = $tempDir
        $script:OutputDir = $null
        $script:UsedNames = @{}
        $script:UsedLocalNames = @{}
        $script:SharedCatalog = $null
        $script:ExtractLocals = $WithExtractLocals.IsPresent
        $script:ResourceCounts = @{}
        foreach ($key in $savedCounts.Keys) { $script:ResourceCounts[$key] = 0 }

        # Don't discard the result: New-TerraformResources returns $false when
        # the syntax gate rejects what it just wrote, and the file is still on
        # disk. Reading it anyway would let the golden cases compare — and pass
        # on — output terraform cannot parse, which is exactly the failure the
        # gate exists to stop.
        if (-not (New-TerraformResources)) {
            throw 'New-TerraformResources failed (see errors above); generated fixture output is not usable'
        }
        return Get-Content -Path (Join-Path $tempDir $OutputFile) -Raw
    }
    finally {
        $script:ResourceData = $savedData
        $script:WorkDir = $savedWorkDir
        $script:UsedNames = $savedNames
        $script:UsedLocalNames = $savedLocalNames
        $script:SharedCatalog = $savedCatalog
        $script:ExtractLocals = $savedExtract
        $script:ResourceCounts = $savedCounts
        $script:OutputDir = $savedOutputDir
        Remove-Item -Path $tempDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Test-SharedValuesGoldenFile {
    <#
    .SYNOPSIS
        Diff both emission modes against checked-in expected output

    .DESCRIPTION
        Catches any unintended change to EITHER path: the literal default (which
        must stay byte-stable forever) and the -ExtractLocals output.
    #>

    $cases = @(
        @{ File = 'expected-literal.tf'; Extract = $false },
        @{ File = 'expected-extractlocals.tf'; Extract = $true }
    )

    $ok = $true
    $regenerated = $false
    foreach ($case in $cases) {
        $raw = Invoke-SharedValuesGeneration -WithExtractLocals:$case.Extract
        $actual = ConvertTo-NormalizedHcl $raw
        $expectedPath = Join-Path $PSScriptRoot "testdata/$($case.File)"

        if ($env:SPA_UPDATE_GOLDEN -eq '1') {
            # Write the RAW generated file, not $actual: a golden made of
            # normalised text is unindented and unreviewable, and would hide any
            # formatting regression from the reader of the diff. Both sides are
            # normalised at comparison time instead. The generation timestamp is
            # dropped so regenerating does not churn the file.
            $goldenLines = @($raw -split "`r?`n" | Where-Object { $_ -notmatch '^\s*# Generated on ' })
            Set-Content -Path $expectedPath -Value ($goldenLines -join "`n") -Encoding UTF8
            Write-WarningMessage "Rewrote golden file $($case.File) (SPA_UPDATE_GOLDEN=1)"
            $regenerated = $true
            continue
        }

        if (-not (Test-Path $expectedPath)) {
            Write-ErrorMessage "Missing golden file: $expectedPath (regenerate with SPA_UPDATE_GOLDEN=1)"
            $ok = $false
            continue
        }

        $expected = ConvertTo-NormalizedHcl (Get-Content -Path $expectedPath -Raw)
        if ($actual -cne $expected) {
            $ok = $false
            Write-ErrorMessage "Generated output differs from $($case.File):"
            $diff = Compare-Object -ReferenceObject ($expected -split "`n") -DifferenceObject ($actual -split "`n")
            foreach ($entry in @($diff | Select-Object -First 30)) {
                $marker = if ($entry.SideIndicator -eq '=>') { 'actual  ' } else { 'expected' }
                Write-Host "    [$marker] $($entry.InputObject)"
            }
        }
    }

    if ($regenerated) {
        # Regenerating is not verifying: nothing was compared, so reporting
        # success here would let a run that rewrote the expectations look
        # exactly like a run that met them. Read the git diff instead.
        Write-ErrorMessage "Golden files were regenerated, not verified — review the diff, then re-run without SPA_UPDATE_GOLDEN"
        return $false
    }

    return $ok
}

function Test-SharedValueCatalog {
    <#
    .SYNOPSIS
        Verify catalogue collection: dedupe, key sanitization, name conflicts
    #>

    $savedData = $script:ResourceData
    $savedLocalNames = $script:UsedLocalNames
    try {
        $script:ResourceData = Get-SharedValuesTestDataset
        $script:UsedLocalNames = @{}
        $catalog = Build-SharedValueCatalog

        # Locations: 0001 and 0002 are named and reused; 000e is uuid-only (two
        # routing domains share it, so it clears the repeat threshold);
        # 0003 is reported under two names, so it is excluded.
        $expectedLocationUuids = @(
            '11111111-1111-1111-1111-000000000001',
            '11111111-1111-1111-1111-000000000002',
            '11111111-1111-1111-1111-00000000000e'
        )
        foreach ($uuid in $expectedLocationUuids) {
            if (-not $catalog.Locations.Contains($uuid)) {
                Write-ErrorMessage "Catalogue is missing resource location $uuid"
                return $false
            }
        }
        if ($catalog.Locations.Contains('11111111-1111-1111-1111-000000000003')) {
            Write-ErrorMessage "Conflicting-name resource location was catalogued; it must stay literal"
            return $false
        }
        # Referenced exactly once each: 000f by the "orphan" routing domain only,
        # 000d by one application's locations[]. Hoisting either buys nothing —
        # there is no second site an edit would have to reach — and costs a
        # locals entry plus an indirection. The threshold applies whether or not
        # the location has a name.
        foreach ($uuid in @('11111111-1111-1111-1111-00000000000f', '11111111-1111-1111-1111-00000000000d')) {
            if ($catalog.Locations.Contains($uuid)) {
                Write-ErrorMessage "Resource location $uuid is referenced once and must stay literal"
                return $false
            }
        }
        # 0004 is "DC North" in one app and "DC NORTH" in another. A case-only
        # rename is still a conflict; a case-insensitive comparison would miss it
        # and silently emit whichever casing happened to be discovered first.
        if ($catalog.Locations.Contains('11111111-1111-1111-1111-000000000004')) {
            Write-ErrorMessage "Resource location renamed only by case was catalogued; it must stay literal"
            return $false
        }
        # aaaa...a is reported by an application and AAAA...A by a routing domain.
        # A uuid is case-insensitive by spec but Terraform compares the strings, so
        # collapsing both onto one locals entry would rewrite one site's value and
        # make the -ExtractLocals plan differ from the literal one.
        if ($catalog.Locations.Contains('aaaa1111-1111-1111-1111-00000000000a')) {
            Write-ErrorMessage "Resource location reported in mixed casing was catalogued; it must stay literal"
            return $false
        }
        if ($catalog.Locations.Count -ne $expectedLocationUuids.Count) {
            Write-ErrorMessage "Expected $($expectedLocationUuids.Count) catalogued locations, got $($catalog.Locations.Count)"
            return $false
        }
        if ($catalog.Locations['11111111-1111-1111-1111-000000000001'].Key -ne 'DC_East') {
            Write-ErrorMessage "Unexpected locals key for DC East: $($catalog.Locations['11111111-1111-1111-1111-000000000001'].Key)"
            return $false
        }

        # Identities: Alice appears in four policies plus the session policy and
        # must be catalogued exactly once; Bob appears twice. Plus "Sales Team",
        # "SALES TEAM" and "for" — five in total. "Empty Token Grp" is NOT
        # catalogued (see the empty-token refusal below).
        if ($catalog.Identities.Count -ne 5) {
            Write-ErrorMessage "Expected 5 catalogued identities, got $($catalog.Identities.Count)"
            return $false
        }

        # Display names differing only in case are different identities. Merging
        # them would emit one policy's metadata under the other's display name.
        # Ordinal, or the two case-only variants would collide in this very lookup.
        $byName = New-OrdinalOrderedDictionary
        foreach ($key in $catalog.Identities.Keys) { $byName[$catalog.Identities[$key].Name] = $catalog.Identities[$key] }
        foreach ($name in @('Sales Team', 'SALES TEAM')) {
            if (-not $byName.Contains($name)) {
                Write-ErrorMessage "Identity '$name' was merged away by a case-insensitive comparison"
                return $false
            }
        }
        if ($byName['Sales Team'].Key -ceq $byName['SALES TEAM'].Key) {
            Write-ErrorMessage "Case-only display-name variants share the locals key '$($byName['Sales Team'].Key)'"
            return $false
        }

        # An HCL keyword cannot be a bare object key: `{ for = {...} }` parses as
        # a for-expression, not a map.
        if (-not $byName.Contains('for')) {
            Write-ErrorMessage "Identity named 'for' was not catalogued"
            return $false
        }
        if ($script:HclReservedWords -ccontains $byName['for'].Key) {
            Write-ErrorMessage "Locals key '$($byName['for'].Key)' is a reserved HCL word"
            return $false
        }

        # A token list with an empty member is not reproducible: the literal
        # session-policy emitter drops falsy values, so collapsing it would make
        # the two emission modes plan differently.
        if ($byName.Contains('Empty Token Grp')) {
            Write-ErrorMessage "Identity with an empty token was catalogued; it must stay literal"
            return $false
        }

        foreach ($key in $catalog.Identities.Keys) {
            $identity = $catalog.Identities[$key]
            if ($identity.Key -notmatch '^[a-zA-Z_][a-zA-Z0-9_]*$') {
                Write-ErrorMessage "Locals key '$($identity.Key)' is not a valid Terraform identifier"
                return $false
            }
            if (($identity.Tokens -join ',') -cne ($key -split "`0")[1]) {
                Write-ErrorMessage "Tokens for '$($identity.Name)' do not rejoin to the original metadata string"
                return $false
            }
        }

        return $true
    }
    catch {
        Write-ErrorMessage "Test-SharedValueCatalog: $_"
        return $false
    }
    finally {
        $script:ResourceData = $savedData
        $script:UsedLocalNames = $savedLocalNames
    }
}

function Test-UserGroupRefExtraction {
    <#
    .SYNOPSIS
        Verify the extractability rules, especially the refusals

    .DESCRIPTION
        A false positive here silently changes what a policy grants, so every
        non-reconstructable shape must return $null and fall back to literals.
    #>

    $savedData = $script:ResourceData
    $savedLocalNames = $script:UsedLocalNames
    $savedCatalog = $script:SharedCatalog
    try {
        $script:ResourceData = Get-SharedValuesTestDataset
        $script:UsedLocalNames = @{}
        $script:SharedCatalog = Build-SharedValueCatalog

        $alice = 'OID:/azuread/00000000-0000-0000-0000-000000000001'
        $aliceSid = 'SID:/example.com/S-1-5-21-1111111111-2222222222-3333333333-1001'
        $aliceJoined = "$alice,$aliceSid"
        $bob = 'OID:/azuread/00000000-0000-0000-0000-000000000002'

        # Should extract: single identity, exact match.
        $single = Resolve-UserGroupRuleRefs @{
            type     = 'TYPE_USERGROUP'
            values   = @($alice, $aliceSid)
            metadata = @{ 'Alice Smith' = $aliceJoined }
        }
        if ($null -eq $single -or $single.Values -notmatch '^local\.users\.[A-Za-z0-9_]+\.tokens$') {
            Write-ErrorMessage "Single-identity rule did not produce a plain tokens reference"
            return $false
        }

        # Should extract: two identities, concat/merge.
        $pair = Resolve-UserGroupRuleRefs @{
            type     = 'TYPE_USERGROUP'
            values   = @($alice, $aliceSid, $bob)
            metadata = [ordered]@{ 'Alice Smith' = $aliceJoined; 'Bob Jones' = $bob }
        }
        if ($null -eq $pair -or $pair.Values -notlike 'concat(*' -or $pair.Metadata -notlike 'merge(*') {
            Write-ErrorMessage "Two-identity rule did not produce concat()/merge()"
            return $false
        }

        # Must refuse: each of these would change the rendered values[].
        $refusals = @(
            @{ Why = 'tokens out of order';   Rule = @{ values = @($aliceSid, $alice); metadata = @{ 'Alice Smith' = $aliceJoined } } },
            @{ Why = 'tokens not contiguous'; Rule = @{ values = @($alice, $bob, $aliceSid); metadata = @{ 'Alice Smith' = $aliceJoined } } },
            @{ Why = 'unaccounted extra value'; Rule = @{ values = @($alice, $aliceSid, 'EMAIL:/e2e/x@example.com'); metadata = @{ 'Alice Smith' = $aliceJoined } } },
            @{ Why = 'no metadata';           Rule = @{ values = @('Everyone'); metadata = @{} } },
            @{ Why = 'no values';             Rule = @{ values = @(); metadata = @{ 'Alice Smith' = $aliceJoined } } },
            @{ Why = 'identity not catalogued'; Rule = @{ values = @('OID:/ad/unknown'); metadata = @{ 'Nobody' = 'OID:/ad/unknown' } } },
            # Trailing comma -> an empty token. The literal session-policy emitter
            # drops falsy values, so collapsing this would emit two tokens where
            # the literal path emits one.
            @{ Why = 'empty token';           Rule = @{ values = @('OID:/azuread/bbbbbbbb-0000-0000-0000-00000000000b', ''); metadata = @{ 'Empty Token Grp' = 'OID:/azuread/bbbbbbbb-0000-0000-0000-00000000000b,' } } },
            # A display name that differs only in case from a catalogued one must
            # not borrow that entry.
            @{ Why = 'case-mismatched display name'; Rule = @{ values = @($alice, $aliceSid); metadata = @{ 'ALICE SMITH' = $aliceJoined } } }
        )
        foreach ($refusal in $refusals) {
            if ($null -ne (Resolve-UserGroupRuleRefs $refusal.Rule)) {
                Write-ErrorMessage "Rule with $($refusal.Why) was extracted; it must fall back to literals"
                return $false
            }
        }

        return $true
    }
    catch {
        Write-ErrorMessage "Test-UserGroupRefExtraction: $_"
        return $false
    }
    finally {
        $script:ResourceData = $savedData
        $script:UsedLocalNames = $savedLocalNames
        $script:SharedCatalog = $savedCatalog
    }
}

# Discovery tests: offline, terraform is replaced by a fake
# ($script:QueryTerraformRunner), so they need no credentials and no tenant.

function Assert-ListTest {
    <#
    .SYNOPSIS
        Report a failed test condition and return its truth value
    #>
    param(
        [bool]$Condition,
        [string]$Message
    )
    if (-not $Condition) {
        Write-ErrorMessage $Message
    }
    return $Condition
}

function Get-FakeListResponder {
    <#
    .SYNOPSIS
        Fake terraform that answers from the query config it is given

    .DESCRIPTION
        The data source type and output name are read from the config, as
        terraform would, so nothing here mirrors the implementation's own
        mapping. Outputs accumulate across queries (as with a remote backend or
        a stale scratch state), so a query reading anything but its own output
        gets another type's data.
    #>
    param(
        [switch]$FailEverything,
        [string]$FailType,
        [string]$DropOutputFor,
        [string]$GarbageOutputFor
    )

    $outputs = @{}
    $last = @{ Type = $null }
    return {
        param($TfArgs, $Cwd, $Config)
        if ($TfArgs[0] -eq 'init') { return @{ ExitCode = 0; Output = 'Terraform has been successfully initialized!' } }
        if ($FailEverything) {
            return @{ ExitCode = 1; Output = @('Error: No value for required variable', 'on provider.tf: variable "client_secret"') }
        }
        if ($TfArgs[0] -eq 'apply') {
            $type = [regex]::Match($Config, 'data\s+"([^"]+)"').Groups[1].Value
            $name = [regex]::Match($Config, 'output\s+"([^"]+)"').Groups[1].Value
            $last.Type = $type
            if ($type -eq $FailType) { return @{ ExitCode = 1; Output = 'Error: 503 Service Unavailable' } }
            $id = [regex]::Match($Config, '(?:id|fqdn)\s*=\s*"([^"]+)"').Groups[1].Value
            $value = switch ($type) {
                'citrixspa_applications' { @{ applications = @(@{ id = 'app-1'; name = 'A' }) } }
                'citrixspa_access_policies' { @{ access_policies = @(@{ id = 'ap-1'; name = 'P' }) } }
                'citrixspa_session_policies' { @{ session_policies = @(@{ id = 'sp-1'; name = 'S' }) } }
                'citrixspa_security_groups' { @{ security_groups = @(@{ id = 'sg-1'; name = 'G' }) } }
                'citrixspa_routing_domains' { @{ routing_domains = @(@{ fqdn = 'a.example.com'; name = 'a' }) } }
                'citrixspa_application' { @{ id = $id; name = "detailed $id" } }
                'citrixspa_access_policy' { @{ id = $id; name = "detailed $id" } }
                'citrixspa_session_policy' { @{ id = $id; name = "detailed $id" } }
                default { @{} }
            }
            if ($type -ne $DropOutputFor) { $outputs[$name] = @{ value = $value } }
            return @{ ExitCode = 0; Output = 'Apply complete!' }
        }
        if ($TfArgs[0] -eq 'output') {
            if ($last.Type -eq $GarbageOutputFor) { return @{ ExitCode = 0; Output = 'not json' } }
            return @{ ExitCode = 0; Output = ($outputs | ConvertTo-Json -Depth 20) }
        }
        return @{ ExitCode = 1; Output = "unexpected terraform $($TfArgs -join ' ')" }
    }.GetNewClosure()
}

function Invoke-FakeTerraformWorkDir {
    <#
    .SYNOPSIS
        Run a scriptblock with a temp WorkDir, default discovery flags and a recording fake terraform

    .DESCRIPTION
        WorkDir gets a provider.tf and terraform.tfvars, as after -Setup.
        $Responder gets (args, cwd, query config) and returns @{ExitCode; Output}.
        Every call is recorded as @{ Args; Cwd; Config; Files; DataDir; Workspace; CliConfig; PluginCache }.
        All global state and TF_* variables the code touches are restored.
    #>
    param(
        [scriptblock]$Responder,
        [scriptblock]$Body
    )

    $names = @('WorkDir', 'QueryTerraformRunner', 'PlanOutput', 'ResourceData', 'UsedNames', 'UsedLocalNames', 'SharedCatalog', 'ExtractLocals', 'ResourceCounts',
        'QueryIndividualDetails', 'DiscoveryDir', 'DiscoveryVarFiles', 'OutputDir', 'WorkDirLock', 'QueriesAttempted', 'DebugMode', 'DebugLevel', 'VerboseMode',
        'DetailsForApps', 'DetailsForPolicies', 'DetailsForRoutingDomains', 'DetailsForSecurityGroups', 'DetailsForSessionPolicies',
        'EnableApps', 'EnablePolicies', 'EnableSessionPolicies', 'EnableSecurityGroups', 'EnableRoutingDomains', 'EnableHybridConfig', 'EnableTerminateAccess', 'EnableCertificates', 'EnableBrowserMode')
    $saved = @{}
    foreach ($name in $names) { $saved[$name] = Get-Variable -Name $name -Scope Script -ValueOnly -ErrorAction SilentlyContinue }
    $envNames = @('TF_DATA_DIR', 'TF_WORKSPACE', 'TF_LOG_PATH', 'TF_LOG_PROVIDER', 'TF_CLI_CONFIG_FILE', 'TF_PLUGIN_CACHE_DIR')
    $savedEnv = @{}
    foreach ($name in $envNames) { $savedEnv[$name] = [Environment]::GetEnvironmentVariable($name) }

    $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) "spa-list-test-$([guid]::NewGuid())"
    New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
    $calls = [System.Collections.Generic.List[hashtable]]::new()
    try {
        foreach ($name in $envNames) { [Environment]::SetEnvironmentVariable($name, $null) }
        $script:WorkDir = (Resolve-Path -LiteralPath $tempDir).Path
        Set-Content -LiteralPath (Join-Path $script:WorkDir 'provider.tf') -Value 'provider "citrixspa" {}' -Encoding UTF8
        Set-Content -LiteralPath (Join-Path $script:WorkDir 'terraform.tfvars') -Value 'customer_id = "c"' -Encoding UTF8
        $script:PlanOutput = Join-Path $script:WorkDir 'tfplan'
        $script:UsedNames = @{}
        $script:UsedLocalNames = @{}
        $script:SharedCatalog = $null
        $script:ExtractLocals = $false
        $script:QueryIndividualDetails = $false
        $script:DiscoveryDir = $null
        $script:OutputDir = $null
        # Debug mode would point TF_LOG_PATH into this temp dir (restored below)
        $script:DebugMode = $false
        $script:VerboseMode = $false
        $script:ResourceCounts = @{}
        foreach ($key in $saved['ResourceCounts'].Keys) { $script:ResourceCounts[$key] = 0 }
        $script:ResourceData = @{}
        foreach ($key in @('applications', 'access_policies', 'session_policies', 'security_groups', 'routing_domains', 'certificates', 'browser_mode', 'hybrid_config', 'terminate_machine_access', 'terminate_user_access')) {
            $script:ResourceData[$key] = @{}
        }
        foreach ($name in @('EnableApps', 'EnablePolicies', 'EnableSessionPolicies', 'EnableSecurityGroups', 'EnableRoutingDomains', 'EnableHybridConfig', 'EnableTerminateAccess')) {
            Set-Variable -Name $name -Scope Script -Value $true
        }
        $script:EnableCertificates = $false
        $script:EnableBrowserMode = $false
        $script:QueryTerraformRunner = {
            param([string[]]$TfArgs)
            $cwd = (Get-Location).Path
            $queryTf = Join-Path $cwd 'query.tf'
            $config = if (Test-Path -LiteralPath $queryTf) { Get-Content -LiteralPath $queryTf -Raw } else { $null }
            $files = @(Get-ChildItem -LiteralPath $cwd -Force | ForEach-Object { $_.Name })
            $calls.Add(@{ Args = $TfArgs; Cwd = $cwd; Config = $config; Files = $files; DataDir = $env:TF_DATA_DIR; Workspace = $env:TF_WORKSPACE; CliConfig = $env:TF_CLI_CONFIG_FILE; PluginCache = $env:TF_PLUGIN_CACHE_DIR })
            return & $Responder $TfArgs $cwd $config
        }.GetNewClosure()
        return & $Body $script:WorkDir $calls
    }
    finally {
        foreach ($name in $saved.Keys) { Set-Variable -Name $name -Scope Script -Value $saved[$name] }
        foreach ($name in $envNames) { [Environment]::SetEnvironmentVariable($name, $savedEnv[$name]) }
        Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Set-ListTestFiles {
    <#
    .SYNOPSIS
        Write sentinel files (relative path => content) into a test WorkDir
    #>
    param([string]$WorkDir, [hashtable]$Files)
    foreach ($file in $Files.Keys) {
        $path = Join-Path $WorkDir $file
        New-Item -ItemType Directory -Path (Split-Path -Parent $path) -Force | Out-Null
        Set-Content -LiteralPath $path -Value $Files[$file] -NoNewline
    }
}

function Test-ListTestFiles {
    <#
    .SYNOPSIS
        True when every sentinel file still has its content
    #>
    param([string]$WorkDir, [hashtable]$Files, [string]$Context)
    $ok = $true
    foreach ($file in $Files.Keys) {
        $path = Join-Path $WorkDir $file
        $same = (Test-Path -LiteralPath $path -PathType Leaf) -and ((Get-Content -LiteralPath $path -Raw) -eq $Files[$file])
        $ok = $ok -and (Assert-ListTest $same "${Context}: $file was deleted or changed")
    }
    return $ok
}

function Test-ListLeavesNoScratch {
    param([string]$WorkDir, [string]$Context)
    $left = @(Get-ChildItem -LiteralPath $WorkDir -Force -Directory | Where-Object { $_.Name -like '.spa-*' })
    return Assert-ListTest ($left.Count -eq 0) "${Context}: scratch directory left behind ($($left.Name -join ', '))"
}

function Test-DiscoveryRunsIsolated {
    <#
    .SYNOPSIS
        Discovery runs only provider.tf + one query, in a scratch root module

    .DESCRIPTION
        Nothing in WorkDir may reach a query: not a previous (even invalid)
        spa_resources.tf / imports.tf, not other user .tf files, not the
        state, the selected workspace or the backend. Each list query must be
        exactly one of the expected data sources, and the scratch directory
        must be gone afterwards.
    #>
    return Invoke-FakeTerraformWorkDir -Responder (Get-FakeListResponder) -Body {
        param($workDir, $calls)
        $sentinels = @{
            'spa_resources.tf'  = "resource `"citrixspa_application`" `"x`" {`n  bogus = 1`n}"
            'imports.tf'        = "import {`n  to = citrixspa_application.gone`n  id = `"missing`"`n}"
            'main.tf'           = 'user config'
            'terraform.tfstate' = 'user state'
        }
        Set-ListTestFiles -WorkDir $workDir -Files $sentinels
        New-Item -ItemType Directory -Path (Join-Path $workDir '.terraform/providers') -Force | Out-Null
        $env:TF_WORKSPACE = 'tenantb'

        $found = Find-Resources 6>$null

        $expected = @('citrixspa_access_policies', 'citrixspa_applications', 'citrixspa_hybrid_config', 'citrixspa_routing_domains', 'citrixspa_security_groups',
            'citrixspa_session_policies', 'citrixspa_terminate_machine_access', 'citrixspa_terminate_user_access')
        $applies = @($calls | Where-Object { $_.Args[0] -eq 'apply' })
        $queried = @($applies | ForEach-Object { [regex]::Matches($_.Config, 'data\s+"([^"]+)"') | ForEach-Object { $_.Groups[1].Value } } | Sort-Object)
        $ok = (Assert-ListTest $found 'discovery should succeed') -and
            (Assert-ListTest ($calls.Count -gt 0 -and $calls[0].Args[0] -eq 'init' -and $calls[0].Args -contains "-plugin-dir=$(Join-Path $workDir '.terraform/providers')") 'discovery dir was not initialised from the installed providers') -and
            (Assert-ListTest (($queried -join ',') -eq ($expected -join ',')) "queried data sources were [$($queried -join ', ')]; expected exactly one query per enabled type")
        foreach ($call in $calls) {
            $what = "terraform $($call.Args -join ' ')"
            $foreign = @($call.Files | Where-Object { $_ -notin @('provider.tf', 'query.tf', '.terraform', '.terraform.lock.hcl', $script:ToolDirMarker) })
            $ok = $ok -and
                (Assert-ListTest ($call.Cwd -ne $workDir -and (Split-Path -Parent $call.Cwd) -eq $workDir) "$what ran outside a WorkDir scratch directory ($($call.Cwd))") -and
                (Assert-ListTest ($foreign.Count -eq 0) "$what saw files from WorkDir: $($foreign -join ', ')") -and
                (Assert-ListTest ($call.DataDir -eq (Join-Path $call.Cwd '.terraform')) "$what used data dir $($call.DataDir)") -and
                (Assert-ListTest (-not $call.Workspace) "$what ran with TF_WORKSPACE=$($call.Workspace)")
            if ($call.Args[0] -eq 'apply') {
                $ok = $ok -and (Assert-ListTest ($call.Args -contains '-input=false') "$what can prompt (no -input=false)") -and
                    (Assert-ListTest ($call.Args -contains "-var-file=$(Join-Path $workDir 'terraform.tfvars')") "$what does not read WorkDir's terraform.tfvars")
            }
        }
        return $ok -and
            (Test-ListTestFiles -WorkDir $workDir -Files $sentinels -Context 'discovery') -and
            (Assert-ListTest ($env:TF_WORKSPACE -eq 'tenantb') 'TF_WORKSPACE was not restored') -and
            (Test-ListLeavesNoScratch -WorkDir $workDir -Context 'discovery')
    }
}

function Test-QueryReadsItsOwnOutput {
    <#
    .SYNOPSIS
        Each query stores its own output, even when earlier outputs are still present
    #>
    return Invoke-FakeTerraformWorkDir -Responder (Get-FakeListResponder) -Body {
        param($workDir, $calls)
        $found = Find-Resources 6>$null
        $d = $script:ResourceData
        return (Assert-ListTest $found 'discovery should succeed') -and
            (Assert-ListTest ($script:QueriesAttempted -eq 8) "expected 8 discovery queries, got $($script:QueriesAttempted)") -and
            (Assert-ListTest ($d['applications']['applications'][0].id -eq 'app-1') 'applications not discovered') -and
            (Assert-ListTest (-not $d['access_policies'].ContainsKey('applications') -and $d['access_policies']['access_policies'][0].id -eq 'ap-1') 'access policies got another query''s data') -and
            (Assert-ListTest (-not $d['session_policies'].ContainsKey('applications') -and $d['session_policies']['session_policies'][0].id -eq 'sp-1') 'session policies got another query''s data') -and
            (Assert-ListTest ($d['security_groups']['security_groups'][0].id -eq 'sg-1') 'security groups not discovered') -and
            (Assert-ListTest ($d['routing_domains']['routing_domains'][0].fqdn -eq 'a.example.com') 'routing domains not discovered') -and
            (Assert-ListTest (-not $d['hybrid_config'].ContainsKey('routing_domains')) 'hybrid config got another query''s data')
    }
}

function Test-EnhancedModeUsesItemQueries {
    <#
    .SYNOPSIS
        Enhanced mode replaces list items with their single-item query results
    #>
    return Invoke-FakeTerraformWorkDir -Responder (Get-FakeListResponder) -Body {
        param($workDir, $calls)
        $script:QueryIndividualDetails = $true
        $script:DetailsForApps = $true
        $script:DetailsForPolicies = $true
        $script:DetailsForSessionPolicies = $true

        $found = Find-Resources 6>$null

        $itemQueries = @($calls | Where-Object { $_.Args[0] -eq 'apply' -and $_.Config -match 'data\s+"[^"]+"\s+"item"' })
        $d = $script:ResourceData
        return (Assert-ListTest $found 'enhanced discovery should succeed') -and
            (Assert-ListTest ($itemQueries.Count -eq 3) "expected 3 single-item queries, got $($itemQueries.Count)") -and
            (Assert-ListTest ($d['applications']['applications'][0].name -eq 'detailed app-1') 'application was not replaced by its item query') -and
            (Assert-ListTest ($d['access_policies']['access_policies'][0].name -eq 'detailed ap-1') 'access policy was not replaced by its item query') -and
            (Assert-ListTest ($d['session_policies']['session_policies'][0].name -eq 'detailed sp-1') 'session policy was not replaced by its item query') -and
            (Test-ListLeavesNoScratch -WorkDir $workDir -Context 'enhanced discovery')
    }
}

function Test-ListReplacesStalePlanAndState {
    <#
    .SYNOPSIS
        A successful -List drops the old tfplan and the active workspace's state only

    .DESCRIPTION
        Covers the default workspace, a selected named workspace (its state
        goes, default's stays; 'Default' is a named one) and a non-local backend (nothing local goes).
        Other workspaces, backups and user copies are never touched.
    #>
    $cases = @(
        @{ Name = 'default workspace'; Environment = $null; Backend = $null; Removed = 'terraform.tfstate' }
        @{ Name = 'tenantb selected'; Environment = 'tenantb'; Backend = $null; Removed = 'terraform.tfstate.d/tenantb/terraform.tfstate' }
        @{ Name = 'Default selected'; Environment = 'Default'; Backend = $null; Removed = 'terraform.tfstate.d/Default/terraform.tfstate' }
        @{ Name = 'http backend'; Environment = $null; Backend = '{"version":3,"backend":{"type":"http","config":{}}}'; Removed = $null }
    )
    $ok = $true
    foreach ($case in $cases) {
        $ok = $ok -and (Invoke-FakeTerraformWorkDir -Responder (Get-FakeListResponder) -Body {
            param($workDir, $calls)
            $all = @{
                'terraform.tfstate'                            = 'default state'
                'terraform.tfstate.d/tenantb/terraform.tfstate' = 'tenantb state'
                'terraform.tfstate.d/other/terraform.tfstate'   = 'other state'
                'terraform.tfstate.d/Default/terraform.tfstate' = 'Default state'
                'terraform.tfstate.backup'                     = 'backup'
                'terraform.tfstate.pre-migration'              = 'user copy'
                'tfplan'                                       = 'old plan'
            }
            Set-ListTestFiles -WorkDir $workDir -Files $all
            if ($case.Environment) { Set-ListTestFiles -WorkDir $workDir -Files @{ '.terraform/environment' = $case.Environment } }
            if ($case.Backend) { Set-ListTestFiles -WorkDir $workDir -Files @{ '.terraform/terraform.tfstate' = $case.Backend } }

            $listed = Invoke-TerraformList -Setup { $true } 6>$null

            $keep = @{}
            foreach ($file in $all.Keys) { if ($file -ne 'tfplan' -and $file -ne $case.Removed) { $keep[$file] = $all[$file] } }
            $r = (Assert-ListTest $listed "$($case.Name): -List should succeed") -and
                (Assert-ListTest ((Get-Content -LiteralPath (Join-Path $workDir 'spa_resources.tf') -Raw) -match 'citrixspa_application') "$($case.Name): new spa_resources.tf was not generated") -and
                (Assert-ListTest (-not (Test-Path -LiteralPath (Join-Path $workDir 'tfplan'))) "$($case.Name): stale tfplan survived")
            if ($case.Removed) {
                $r = $r -and (Assert-ListTest (-not (Test-Path -LiteralPath (Join-Path $workDir $case.Removed))) "$($case.Name): stale $($case.Removed) survived")
            }
            return $r -and (Test-ListTestFiles -WorkDir $workDir -Files $keep -Context $case.Name) -and (Test-ListLeavesNoScratch -WorkDir $workDir -Context $case.Name)
        })
    }
    return $ok
}

function Test-FailedDiscoveryWritesNothing {
    <#
    .SYNOPSIS
        Any failed or missing query fails -List and leaves the output and state alone

    .DESCRIPTION
        Partial data would drop a whole resource type from the export and still
        report success. The old tfplan goes in every case: -Apply would apply
        it without re-planning.
    #>
    $cases = @(
        @{ Name = 'every query failed'; Responder = (Get-FakeListResponder -FailEverything); Disable = $false }
        @{ Name = 'no query ran'; Responder = (Get-FakeListResponder); Disable = $true }
        @{ Name = 'applications query failed'; Responder = (Get-FakeListResponder -FailType 'citrixspa_applications'); Disable = $false }
        @{ Name = 'routing domains output missing'; Responder = (Get-FakeListResponder -DropOutputFor 'citrixspa_routing_domains'); Disable = $false }
        @{ Name = 'session policies output unparsable'; Responder = (Get-FakeListResponder -GarbageOutputFor 'citrixspa_session_policies'); Disable = $false }
    )
    $ok = $true
    foreach ($case in $cases) {
        $ok = $ok -and (Invoke-FakeTerraformWorkDir -Responder $case.Responder -Body {
            param($workDir, $calls)
            if ($case.Disable) {
                foreach ($name in @('EnableApps', 'EnablePolicies', 'EnableSessionPolicies', 'EnableSecurityGroups', 'EnableRoutingDomains', 'EnableHybridConfig', 'EnableTerminateAccess')) {
                    Set-Variable -Name $name -Scope Script -Value $false
                }
            }
            $kept = @{ 'spa_resources.tf' = 'old resources'; 'imports.tf' = 'old imports'; 'terraform.tfstate' = 'old state' }
            Set-ListTestFiles -WorkDir $workDir -Files ($kept + @{ 'tfplan' = 'old plan' })

            $result = Invoke-TerraformList -Setup { $true } 6>$null

            return (Assert-ListTest (-not $result) "$($case.Name): -List must fail") -and
                (Test-ListTestFiles -WorkDir $workDir -Files $kept -Context $case.Name) -and
                (Assert-ListTest (-not (Test-Path -LiteralPath (Join-Path $workDir 'tfplan'))) "$($case.Name): stale tfplan survived") -and
                (Test-ListLeavesNoScratch -WorkDir $workDir -Context $case.Name)
        })
    }
    return $ok
}

function Test-FailedGenerationWritesNothing {
    <#
    .SYNOPSIS
        A failed generation step publishes nothing and keeps the state

    .DESCRIPTION
        Covers the HCL syntax gate rejecting spa_resources.tf, an imports.tf
        writer that leaks $true next to its $false, and New-TerraformResources
        itself leaking $true next to $false: success must be exactly $true at
        both levels (Test-IsTrue).
    #>
    $original = (Get-Item -LiteralPath 'function:New-TerraformResources').ScriptBlock
    $cases = @(
        @{ Name = 'HCL syntax gate rejected spa_resources.tf'; Override = 'Confirm-GeneratedHclParses'; With = { return $false } }
        @{ Name = 'imports writer leaked $true with $false'; Override = 'New-MinimalImportBlocks'; With = { $true; return $false } }
        @{ Name = 'generation leaked $false with $true'; Override = 'New-TerraformResources'; With = { $r = & $original; $false; $r }.GetNewClosure() }
    )
    $ok = $true
    foreach ($case in $cases) {
        $real = (Get-Item -LiteralPath "function:$($case.Override)").ScriptBlock
        try {
            Set-Item -LiteralPath "function:script:$($case.Override)" -Value $case.With
            $ok = $ok -and (Invoke-FakeTerraformWorkDir -Responder (Get-FakeListResponder) -Body {
            param($workDir, $calls)
            # Nothing discovered emits no import blocks, so New-MinimalImportBlocks runs
            foreach ($key in @($script:ResourceData.Keys)) { $script:ResourceData[$key] = @{} }
            $kept = @{ 'spa_resources.tf' = 'old resources'; 'imports.tf' = 'old imports'; 'terraform.tfstate' = 'old state' }
            Set-ListTestFiles -WorkDir $workDir -Files $kept
            $script:EnableApps = $false; $script:EnablePolicies = $false; $script:EnableSessionPolicies = $false
            $script:EnableSecurityGroups = $false; $script:EnableRoutingDomains = $false; $script:EnableHybridConfig = $false

            $result = Invoke-TerraformList -Setup { $true } 6>$null 2>$null

            $tfFiles = @(Get-ChildItem -LiteralPath $workDir -Filter '*.tf' | ForEach-Object { $_.Name } | Sort-Object)
            return (Assert-ListTest (-not $result) "$($case.Name): -List must fail") -and
                (Test-ListTestFiles -WorkDir $workDir -Files $kept -Context $case.Name) -and
                (Assert-ListTest (($tfFiles -join ',') -eq 'imports.tf,provider.tf,spa_resources.tf') "$($case.Name): unexpected .tf files in WorkDir: $($tfFiles -join ', ')") -and
                (Test-ListLeavesNoScratch -WorkDir $workDir -Context $case.Name)
            })
        }
        finally {
            Set-Item -LiteralPath "function:script:$($case.Override)" -Value $real
        }
    }
    return $ok
}

function Test-RejectedImportsTfPublishesNothing {
    <#
    .SYNOPSIS
        An imports.tf the syntax gate rejects fails -List and publishes nothing
    #>
    $real = (Get-Item -LiteralPath 'function:Confirm-GeneratedHclParses').ScriptBlock
    $script:HclGateLeaves = @()
    try {
        Set-Item -LiteralPath 'function:script:Confirm-GeneratedHclParses' -Value {
            param([string]$Path)
            $leaf = Split-Path -Leaf $Path
            $script:HclGateLeaves += $leaf
            return ($leaf -ne 'imports.tf')
        }
        return Invoke-FakeTerraformWorkDir -Responder (Get-FakeListResponder) -Body {
            param($workDir, $calls)
            $kept = @{ 'spa_resources.tf' = 'old resources'; 'imports.tf' = 'old imports'; 'terraform.tfstate' = 'old state' }
            Set-ListTestFiles -WorkDir $workDir -Files $kept

            $result = Invoke-TerraformList -Setup { $true } 6>$null 2>$null

            return (Assert-ListTest (-not $result) 'rejected imports.tf: -List must fail') -and
                (Assert-ListTest ($script:HclGateLeaves -contains 'imports.tf') 'the syntax gate never ran on imports.tf') -and
                (Test-ListTestFiles -WorkDir $workDir -Files $kept -Context 'rejected imports.tf') -and
                (Test-ListLeavesNoScratch -WorkDir $workDir -Context 'rejected imports.tf')
        }
    }
    finally {
        Set-Item -LiteralPath 'function:script:Confirm-GeneratedHclParses' -Value $real
        Remove-Variable -Name HclGateLeaves -Scope Script -ErrorAction SilentlyContinue
    }
}

function Test-UndeletableStateFailsList {
    <#
    .SYNOPSIS
        If the old state cannot be deleted, -List fails and publishes nothing
    #>
    return Invoke-FakeTerraformWorkDir -Responder (Get-FakeListResponder) -Body {
        param($workDir, $calls)
        $kept = @{ 'spa_resources.tf' = 'old resources'; 'imports.tf' = 'old imports'; 'terraform.tfstate.d/locked/terraform.tfstate' = 'old state' }
        Set-ListTestFiles -WorkDir $workDir -Files ($kept + @{ '.terraform/environment' = 'locked' })
        $lockedDir = Join-Path $workDir 'terraform.tfstate.d/locked'
        $statePath = Join-Path $lockedDir 'terraform.tfstate'
        $handle = $null
        try {
            # Windows refuses to delete an open file; elsewhere a read-only directory does
            if ($IsWindows) {
                # Read sharing keeps it readable for the file check but not movable or deletable
                $handle = [System.IO.File]::Open($statePath, 'Open', 'Read', 'Read')
            }
            else {
                & chmod 555 $lockedDir
                try { Remove-Item -LiteralPath $statePath -Force -ErrorAction Stop } catch { }
                if (-not (Test-Path -LiteralPath $statePath)) {
                    Write-Status "cannot make a file undeletable here (running as root?); skipping"
                    return $true
                }
            }

            $result = Invoke-TerraformList -Setup { $true } 6>$null

            return (Assert-ListTest (-not $result) '-List must fail when the old state cannot be deleted') -and
                (Test-ListTestFiles -WorkDir $workDir -Files $kept -Context 'undeletable state') -and
                (Test-ListLeavesNoScratch -WorkDir $workDir -Context 'undeletable state')
        }
        finally {
            if ($handle) { $handle.Dispose() }
            if (-not $IsWindows) { & chmod 755 $lockedDir }
        }
    }
}

function Test-PublishIsAllOrNothing {
    <#
    .SYNOPSIS
        If imports.tf cannot be replaced, the old files and the old state all come back

    .DESCRIPTION
        imports.tf is a directory, so publishing fails after the state and
        spa_resources.tf were already moved. Covers a re-run (old files exist)
        and a first run (no old files: the new spa_resources.tf must not stay).
    #>
    $cases = @(
        @{ Name = 're-run'; Files = @{ 'spa_resources.tf' = 'old resources'; 'terraform.tfstate' = 'old state' } }
        @{ Name = 'first run'; Files = @{ 'terraform.tfstate' = 'old state' } }
    )
    $ok = $true
    foreach ($case in $cases) {
        $ok = $ok -and (Invoke-FakeTerraformWorkDir -Responder (Get-FakeListResponder) -Body {
            param($workDir, $calls)
            Set-ListTestFiles -WorkDir $workDir -Files $case.Files
            New-Item -ItemType Directory -Path (Join-Path $workDir 'imports.tf/keep') -Force | Out-Null

            $listed = Invoke-TerraformList -Setup { $true } 6>$null

            $r = (Assert-ListTest (-not $listed) "$($case.Name): -List must fail when imports.tf cannot be replaced") -and
                (Test-ListTestFiles -WorkDir $workDir -Files $case.Files -Context $case.Name) -and
                (Assert-ListTest (Test-Path -LiteralPath (Join-Path $workDir 'imports.tf/keep')) "$($case.Name): the imports.tf directory was changed") -and
                (Test-ListLeavesNoScratch -WorkDir $workDir -Context $case.Name)
            if (-not $case.Files.ContainsKey('spa_resources.tf')) {
                $r = $r -and (Assert-ListTest (-not (Test-Path -LiteralPath (Join-Path $workDir 'spa_resources.tf'))) "$($case.Name): a new spa_resources.tf was left without its imports")
            }
            return $r
        })
    }
    return $ok
}

function Test-InterruptedPublishIsRestored {
    <#
    .SYNOPSIS
        A publish killed half-way is kept by the sweep, blocks -Plan / -Apply and is rolled back by the next -List

    .DESCRIPTION
        The kill is simulated with the real Publish-GeneratedFiles: imports.tf
        is a directory, so the run stops after the state and spa_resources.tf
        were replaced, and the rollback is suppressed as if the process died.
        Covers a re-run (originals come back) and a first run (the new
        spa_resources.tf goes).
    #>
    $cases = @(
        @{ Name = 're-run'; Files = @{ 'spa_resources.tf' = 'old resources'; 'terraform.tfstate' = 'old state' } }
        @{ Name = 'first run'; Files = @{} }
    )
    $real = (Get-Item -LiteralPath 'function:Restore-PublishJournal').ScriptBlock
    $ok = $true
    foreach ($case in $cases) {
        $ok = $ok -and (Invoke-FakeTerraformWorkDir -Responder (Get-FakeListResponder -FailEverything) -Body {
            param($workDir, $calls)
            Set-ListTestFiles -WorkDir $workDir -Files $case.Files
            New-Item -ItemType Directory -Path (Join-Path $workDir 'imports.tf/keep') -Force | Out-Null
            $staging = New-ToolScratchDir -Kind 'output'
            Set-ListTestFiles -WorkDir $staging -Files @{ 'spa_resources.tf' = 'new resources'; 'imports.tf' = 'new imports' }
            try {
                Set-Item -LiteralPath 'function:script:Restore-PublishJournal' -Value { return $false }
                $null = Publish-GeneratedFiles -From $staging 6>$null 2>$null
            }
            finally {
                Set-Item -LiteralPath 'function:script:Restore-PublishJournal' -Value $real
            }
            $r = (Assert-ListTest ((Get-Content -LiteralPath (Join-Path $workDir 'spa_resources.tf') -Raw) -eq 'new resources') "$($case.Name): setup did not leave a half-published WorkDir")
            Remove-StaleToolDirs
            $r = $r -and (Assert-ListTest (Test-Path -LiteralPath $staging) "$($case.Name): the sweep deleted the recovery copies") -and
                (Assert-ListTest (-not (Test-NoInterruptedPublish 6>$null)) "$($case.Name): -Plan / -Apply would run on a half-published WorkDir")

            $listed = Invoke-TerraformList -Setup { $true } 6>$null 2>$null

            $r = $r -and (Assert-ListTest (-not $listed) "$($case.Name): -List with failing discovery must fail") -and
                (Test-ListTestFiles -WorkDir $workDir -Files $case.Files -Context $case.Name) -and
                (Assert-ListTest (Test-Path -LiteralPath (Join-Path $workDir 'imports.tf/keep')) "$($case.Name): the imports.tf directory was changed") -and
                (Assert-ListTest (Test-NoInterruptedPublish) "$($case.Name): the interrupted publish was not cleared") -and
                (Test-ListLeavesNoScratch -WorkDir $workDir -Context $case.Name)
            if (-not $case.Files.ContainsKey('spa_resources.tf')) {
                $r = $r -and (Assert-ListTest (-not (Test-Path -LiteralPath (Join-Path $workDir 'spa_resources.tf'))) "$($case.Name): the half-published spa_resources.tf was kept")
            }
            return $r
        })
    }
    return $ok
}

function Invoke-FrozenPublish {
    <#
    .SYNOPSIS
        Leave WorkDir half-published, as if -List was killed mid-publish

    .DESCRIPTION
        imports.tf is a directory, so the real Publish-GeneratedFiles stops
        after the state and spa_resources.tf were moved; the rollback is
        suppressed. Returns the staging directory.
    #>
    param([string]$WorkDir)
    New-Item -ItemType Directory -Path (Join-Path $WorkDir 'imports.tf/keep') -Force | Out-Null
    $staging = New-ToolScratchDir -Kind 'output'
    Set-ListTestFiles -WorkDir $staging -Files @{ 'spa_resources.tf' = 'new resources'; 'imports.tf' = 'new imports' }
    $real = (Get-Item -LiteralPath 'function:Restore-PublishJournal').ScriptBlock
    try {
        Set-Item -LiteralPath 'function:script:Restore-PublishJournal' -Value { return $false }
        $null = Publish-GeneratedFiles -From $staging 6>$null 2>$null
    }
    finally {
        Set-Item -LiteralPath 'function:script:Restore-PublishJournal' -Value $real
    }
    return $staging
}

function Test-CommittedPublishIsNotReplayed {
    <#
    .SYNOPSIS
        A committed publish drops its journal first, so a cleanup killed half-way cannot roll it back

    .DESCRIPTION
        NTFS deletes the marker before publish.json; simulate a kill after the
        marker and one previous* copy went.
    #>
    return Invoke-FakeTerraformWorkDir -Responder (Get-FakeListResponder) -Body {
        param($workDir, $calls)
        Set-ListTestFiles -WorkDir $workDir -Files @{ 'spa_resources.tf' = 'old resources'; 'imports.tf' = 'old imports'; 'terraform.tfstate' = 'old state' }
        $staging = New-ToolScratchDir -Kind 'output'
        Set-ListTestFiles -WorkDir $staging -Files @{ 'spa_resources.tf' = 'new resources'; 'imports.tf' = 'new imports' }

        $result = Publish-GeneratedFiles -From $staging 6>$null

        $r = (Assert-ListTest ($result.Ok -eq $true) 'publish should succeed') -and
            (Assert-ListTest (-not (Test-Path -LiteralPath (Join-Path $staging $script:PublishJournal))) 'the journal outlived the commit')
        Remove-Item -LiteralPath (Join-Path $staging $script:ToolDirMarker), (Join-Path $staging 'previous-spa_resources.tf') -Force
        $r = $r -and
            (Assert-ListTest (Test-IsTrue (Restore-InterruptedPublish 6>$null)) 'recovery should have nothing to do') -and
            (Assert-ListTest (Test-NoInterruptedPublish 6>$null) 'a committed publish looks interrupted') -and
            (Test-ListTestFiles -WorkDir $workDir -Files @{ 'spa_resources.tf' = 'new resources'; 'imports.tf' = 'new imports' } -Context 'committed') -and
            (Assert-ListTest (-not (Test-Path -LiteralPath (Join-Path $workDir 'terraform.tfstate'))) 'committed: the old state came back')
        Remove-Item -LiteralPath $staging -Recurse -Force
        return $r
    }
}

function Test-RestoreWithMissingCopyFails {
    <#
    .SYNOPSIS
        A rollback whose previous* copy is gone fails and keeps the journal, instead of reporting success
    #>
    return Invoke-FakeTerraformWorkDir -Responder (Get-FakeListResponder) -Body {
        param($workDir, $calls)
        Set-ListTestFiles -WorkDir $workDir -Files @{ 'spa_resources.tf' = 'old resources'; 'terraform.tfstate' = 'old state' }
        $staging = Invoke-FrozenPublish -WorkDir $workDir
        Remove-Item -LiteralPath (Join-Path $staging 'previous-spa_resources.tf') -Force

        $restored = Restore-PublishJournal -Dir $staging 6>$null 2>$null

        $r = (Assert-ListTest (-not (Test-IsTrue $restored)) 'the rollback reported success without the previous spa_resources.tf') -and
            (Assert-ListTest (-not (Test-NoInterruptedPublish 6>$null 2>$null)) 'the unfinished rollback was no longer blocking -Plan / -Apply') -and
            (Test-ListTestFiles -WorkDir $workDir -Files @{ 'terraform.tfstate' = 'old state' } -Context 'missing copy')
        Remove-Item -LiteralPath $staging -Recurse -Force
        return $r
    }
}

function Test-CleanRestoresInterruptedPublish {
    <#
    .SYNOPSIS
        -Clean rolls back a half-published -List: a named workspace's state, kept only in the recovery copy, survives
    #>
    return Invoke-FakeTerraformWorkDir -Responder (Get-FakeListResponder) -Body {
        param($workDir, $calls)
        $state = @{ 'terraform.tfstate.d/tenantb/terraform.tfstate' = 'tenantb state' }
        Set-ListTestFiles -WorkDir $workDir -Files ($state + @{ '.terraform/environment' = 'tenantb'; 'spa_resources.tf' = 'old resources' })
        $null = Invoke-FrozenPublish -WorkDir $workDir

        $cleaned = Remove-TempFiles 6>$null 2>$null

        return (Assert-ListTest (Test-IsTrue $cleaned) '-Clean should succeed') -and
            (Test-ListTestFiles -WorkDir $workDir -Files $state -Context '-Clean') -and
            (Assert-ListTest (-not (Test-Path -LiteralPath (Join-Path $workDir 'spa_resources.tf'))) '-Clean kept spa_resources.tf') -and
            (Test-ListLeavesNoScratch -WorkDir $workDir -Context '-Clean')
    }
}

function Test-CleanRefusedWhileLocked {
    <#
    .SYNOPSIS
        -Clean while another run holds the WorkDir lock fails and deletes nothing
    #>
    return Invoke-FakeTerraformWorkDir -Responder (Get-FakeListResponder) -Body {
        param($workDir, $calls)
        $kept = @{ 'spa_resources.tf' = 'old resources'; 'imports.tf' = 'old imports'; 'terraform.tfstate' = 'old state'; '.terraform/environment' = 'default' }
        Set-ListTestFiles -WorkDir $workDir -Files $kept
        $other = [System.IO.File]::Open((Join-Path $workDir $script:LockFileName), 'OpenOrCreate', 'ReadWrite', 'None')
        try {
            $cleaned = Remove-TempFiles 6>$null 2>$null
        }
        finally {
            $other.Dispose()
        }
        return (Assert-ListTest (-not (Test-IsTrue $cleaned)) '-Clean must fail while another run holds the lock') -and
            (Test-ListTestFiles -WorkDir $workDir -Files $kept -Context 'locked -Clean')
    }
}

function Set-StateRestoreBlocker {
    <#
    .SYNOPSIS
        Put a non-empty directory where the state goes back, so restoring it fails
    #>
    param([string]$WorkDir)
    New-Item -ItemType Directory -Path (Join-Path $WorkDir 'terraform.tfstate/blocker') -Force | Out-Null
}

function Test-RollbackCanBeRetried {
    <#
    .SYNOPSIS
        A rollback that failed part-way (or was killed) succeeds when run again

    .DESCRIPTION
        The first run restores spa_resources.tf and fails on the state; the
        previous* copies must still be there for the second run.
    #>
    return Invoke-FakeTerraformWorkDir -Responder (Get-FakeListResponder) -Body {
        param($workDir, $calls)
        $old = @{ 'spa_resources.tf' = 'old resources'; 'terraform.tfstate' = 'old state' }
        Set-ListTestFiles -WorkDir $workDir -Files $old
        $staging = Invoke-FrozenPublish -WorkDir $workDir
        Set-StateRestoreBlocker -WorkDir $workDir

        $first = Restore-PublishJournal -Dir $staging 6>$null 2>$null
        Remove-Item -LiteralPath (Join-Path $workDir 'terraform.tfstate') -Recurse -Force
        $second = Restore-PublishJournal -Dir $staging 6>$null 2>$null

        $r = (Assert-ListTest (-not (Test-IsTrue $first)) 'the blocked rollback should fail') -and
            (Assert-ListTest (Test-IsTrue $second) 'running the rollback again should succeed') -and
            (Test-ListTestFiles -WorkDir $workDir -Files $old -Context 'retried rollback') -and
            (Assert-ListTest (Test-NoInterruptedPublish 6>$null 2>$null) 'the finished rollback still blocks -Plan / -Apply')
        Remove-Item -LiteralPath $staging -Recurse -Force
        return $r
    }
}

function Test-CleanStopsOnFailedRollback {
    <#
    .SYNOPSIS
        -Clean deletes nothing when the interrupted -List cannot be fully restored
    #>
    return Invoke-FakeTerraformWorkDir -Responder (Get-FakeListResponder) -Body {
        param($workDir, $calls)
        Set-ListTestFiles -WorkDir $workDir -Files @{ 'spa_resources.tf' = 'old resources'; 'terraform.tfstate' = 'old state' }
        $staging = Invoke-FrozenPublish -WorkDir $workDir
        Set-StateRestoreBlocker -WorkDir $workDir

        $cleaned = Remove-TempFiles 6>$null 2>$null

        return (Assert-ListTest (-not (Test-IsTrue $cleaned)) '-Clean must fail when the rollback fails') -and
            (Test-ListTestFiles -WorkDir $workDir -Files @{ 'spa_resources.tf' = 'old resources' } -Context '-Clean after failed rollback') -and
            (Test-ListTestFiles -WorkDir $staging -Files @{ 'previous.tfstate' = 'old state' } -Context '-Clean after failed rollback') -and
            (Assert-ListTest (-not (Test-NoInterruptedPublish 6>$null 2>$null)) 'the unfinished rollback must keep blocking -Plan / -Apply')
    }
}

function Test-PlanRefusedWhileLocked {
    <#
    .SYNOPSIS
        -Plan / -Apply / -Update / -Validate do not run while another run holds the lock, and run once it is free
    #>
    return Invoke-FakeTerraformWorkDir -Responder (Get-FakeListResponder) -Body {
        param($workDir, $calls)
        $ran = [ref]$false
        $other = [System.IO.File]::Open((Join-Path $workDir $script:LockFileName), 'OpenOrCreate', 'ReadWrite', 'None')
        try {
            $blocked = Invoke-WithWorkDirLock { $ran.Value = $true; $true }.GetNewClosure() 6>$null 2>$null
        }
        finally {
            $other.Dispose()
        }
        $r = (Assert-ListTest (-not (Test-IsTrue $blocked)) 'must fail while another run holds the lock') -and
            (Assert-ListTest (-not $ran.Value) 'the operation ran while another run held the lock')
        $free = Invoke-WithWorkDirLock { $ran.Value = $true; $true }.GetNewClosure() 6>$null 2>$null
        return $r -and (Assert-ListTest ((Test-IsTrue $free) -and $ran.Value) 'must run once the lock is free') -and
            (Assert-ListTest ($null -eq $script:WorkDirLock) 'the lock was not released')
    }
}

function Test-ConcurrentListRefused {
    <#
    .SYNOPSIS
        A -List while another run holds the WorkDir lock fails and touches nothing

    .DESCRIPTION
        The other run's scratch directory must survive; once the lock is free,
        a -List sweeps it as an orphan.
    #>
    return Invoke-FakeTerraformWorkDir -Responder (Get-FakeListResponder) -Body {
        param($workDir, $calls)
        $kept = @{ 'spa_resources.tf' = 'old resources'; 'imports.tf' = 'old imports'; 'terraform.tfstate' = 'old state'; 'tfplan' = 'old plan' }
        Set-ListTestFiles -WorkDir $workDir -Files $kept
        $busy = Join-Path $workDir '.spa-discovery-0123456789abcdef0123456789abcdef'
        Set-ListTestFiles -WorkDir $workDir -Files @{ ".spa-discovery-0123456789abcdef0123456789abcdef/$($script:ToolDirMarker)" = 'x' }
        $other = [System.IO.File]::Open((Join-Path $workDir $script:LockFileName), 'OpenOrCreate', 'ReadWrite', 'None')
        try {
            $blocked = Invoke-TerraformList -Setup { $true } 6>$null 2>$null
        }
        finally {
            $other.Dispose()
        }
        $r = (Assert-ListTest (-not $blocked) '-List must fail while another run holds the lock') -and
            (Assert-ListTest ($calls.Count -eq 0) 'terraform ran while another run held the lock') -and
            (Test-ListTestFiles -WorkDir $workDir -Files $kept -Context 'concurrent -List') -and
            (Assert-ListTest (Test-Path -LiteralPath $busy) "the other run's scratch directory was deleted")
        if (-not $r) { return $false }

        $listed = Invoke-TerraformList -Setup { $true } 6>$null
        return (Assert-ListTest $listed '-List must succeed once the lock is free') -and
            (Assert-ListTest (-not (Test-Path -LiteralPath $busy)) 'an orphaned scratch directory was not removed') -and
            (Assert-ListTest ($null -eq $script:WorkDirLock) 'the lock was not released')
    }
}

function Test-NoTypeEnabledSkipsSetup {
    <#
    .SYNOPSIS
        With no resource type enabled, -List fails before terraform init
    #>
    return Invoke-FakeTerraformWorkDir -Responder (Get-FakeListResponder) -Body {
        param($workDir, $calls)
        foreach ($name in @('EnableApps', 'EnablePolicies', 'EnableSessionPolicies', 'EnableSecurityGroups', 'EnableRoutingDomains', 'EnableHybridConfig', 'EnableTerminateAccess')) {
            Set-Variable -Name $name -Scope Script -Value $false
        }
        $setupRan = @{ Value = $false }
        $listed = Invoke-TerraformList -Setup { $setupRan.Value = $true; $true }.GetNewClosure() 6>$null 2>$null
        return (Assert-ListTest (-not $listed) '-List must fail with no type enabled') -and
            (Assert-ListTest (-not $setupRan.Value) 'setup (terraform init) ran although no type is enabled') -and
            (Assert-ListTest ($calls.Count -eq 0) 'terraform ran although no type is enabled')
    }
}

function Test-DiscoveryHonoursWorkDirSettings {
    <#
    .SYNOPSIS
        Discovery reads var files in terraform's order and resolves relative CLI paths against WorkDir

    .DESCRIPTION
        Terraform loads *.auto.tfvars(.json) in ordinal name order ('B' before
        'a'), last value wins, hidden files included; the suffix is
        case-sensitive (u.AUTO.TFVARS is not loaded). A relative TF_CLI_CONFIG_FILE / TF_PLUGIN_CACHE_DIR
        means WorkDir for -Plan / -Apply, so it must mean WorkDir for discovery.
    #>
    return Invoke-FakeTerraformWorkDir -Responder (Get-FakeListResponder) -Body {
        param($workDir, $calls)
        Set-ListTestFiles -WorkDir $workDir -Files @{ 'a.auto.tfvars' = ''; 'B.auto.tfvars' = ''; 'c.auto.tfvars.json' = '{}'; 'terraform.tfvars.json' = '{}'; '.h.auto.tfvars' = ''; 'u.AUTO.TFVARS' = '' }
        $hidden = Get-Item -LiteralPath (Join-Path $workDir '.h.auto.tfvars') -Force
        $hidden.Attributes = $hidden.Attributes -bor [System.IO.FileAttributes]::Hidden
        $env:TF_CLI_CONFIG_FILE = 'dev.tfrc'
        $env:TF_PLUGIN_CACHE_DIR = 'plugin-cache'

        $found = Find-Resources 6>$null

        $expected = @('terraform.tfvars', 'terraform.tfvars.json', '.h.auto.tfvars', 'B.auto.tfvars', 'a.auto.tfvars', 'c.auto.tfvars.json') | ForEach-Object { "-var-file=$(Join-Path $workDir $_)" }
        $ok = (Assert-ListTest $found 'discovery should succeed') -and
            (Assert-ListTest ($env:TF_CLI_CONFIG_FILE -eq 'dev.tfrc' -and $env:TF_PLUGIN_CACHE_DIR -eq 'plugin-cache') 'TF_CLI_CONFIG_FILE / TF_PLUGIN_CACHE_DIR were not restored')
        foreach ($call in $calls) {
            $what = "terraform $($call.Args -join ' ')"
            $ok = $ok -and
                (Assert-ListTest ($call.CliConfig -eq (Join-Path $workDir 'dev.tfrc')) "$what used TF_CLI_CONFIG_FILE=$($call.CliConfig)") -and
                (Assert-ListTest ($call.PluginCache -eq (Join-Path $workDir 'plugin-cache')) "$what used TF_PLUGIN_CACHE_DIR=$($call.PluginCache)")
            if ($call.Args[0] -eq 'apply') {
                $varFiles = @($call.Args | Where-Object { $_ -like '-var-file=*' })
                $ok = $ok -and (Assert-ListTest (($varFiles -join '|') -ceq ($expected -join '|')) "$what var files in wrong order: $($varFiles -join ', ')")
            }
        }
        return $ok
    }
}

function Test-HybridConfigGated {
    <#
    .SYNOPSIS
        The hybrid config data source is emitted only for a queried result, whatever -Enable says

    .DESCRIPTION
        An unqueried (disabled) type keeps its empty placeholder, so the data
        alone decides; tying the gate to -Enable as well would make the golden
        test depend on the -Enable the suite was started with.
    #>
    $savedFlag = $script:EnableHybridConfig
    try {
        $outputs = @{}
        foreach ($flag in @($false, $true)) {
            $script:EnableHybridConfig = $flag
            # The header's generation timestamp is not part of the comparison
            $outputs["placeholder-$flag"] = (Invoke-SharedValuesGeneration -ExtraData @{ hybrid_config = @{} } 6>$null) -replace '# Generated on .*', ''
            $outputs["queried-$flag"] = (Invoke-SharedValuesGeneration -ExtraData @{ hybrid_config = @{ timestamp = 't'; source = 'terraform_query' } } 6>$null) -replace '# Generated on .*', ''
        }
        return (Assert-ListTest ($outputs['placeholder-True'] -notmatch 'citrixspa_hybrid_config') 'an unqueried (empty) hybrid config was emitted') -and
            (Assert-ListTest ($outputs['queried-True'] -match 'citrixspa_hybrid_config') 'a queried hybrid config must be emitted') -and
            (Assert-ListTest ($outputs['placeholder-False'] -eq $outputs['placeholder-True'] -and $outputs['queried-False'] -eq $outputs['queried-True']) 'generated output depends on -Enable, not on the data')
    }
    finally {
        $script:EnableHybridConfig = $savedFlag
    }
}

# =============================================================================
# TERRAFORM OPERATION FUNCTIONS
# =============================================================================

function Invoke-TerraformPlan {
    <#
    .SYNOPSIS
        Run terraform plan
    #>
    
    Write-Header "Running Terraform Plan"
    
    Push-Location $script:WorkDir
    try {
        
        if ($script:DebugMode) {
            $env:TF_LOG = $script:DebugLevel
            $env:TF_LOG_PROVIDER = $script:DebugLevel
            $env:TF_LOG_PATH = Join-Path $script:WorkDir "debug-terraform-plan.log"
        }
        
        # Build plan arguments with -out and -generate-config-out like Python
        $planArgs = @('plan', '-out', $script:PlanOutput, '-generate-config-out', 'terraform-config-out')
        
        $process = Start-Process -FilePath 'terraform' -ArgumentList $planArgs -Wait -NoNewWindow -PassThru -RedirectStandardOutput 'plan_out.txt' -RedirectStandardError 'plan_err.txt'
        
        $stdout = Get-Content 'plan_out.txt' -Raw -ErrorAction SilentlyContinue
        $stderr = Get-Content 'plan_err.txt' -Raw -ErrorAction SilentlyContinue
        
        Remove-Item 'plan_out.txt', 'plan_err.txt' -Force -ErrorAction SilentlyContinue
        
        if ($stdout) {
            Write-Host $stdout
        }
        
        if ($process.ExitCode -ne 0) {
            if ($stderr) {
                Write-ErrorMessage $stderr
            }
            return $false
        }
        
        Write-SuccessMessage "Terraform plan completed successfully!"
        return $true
    }
    catch {
        Write-ErrorMessage "Error running terraform plan: $_"
        return $false
    }
    finally {
        Pop-Location
    }
}

function Invoke-TerraformPlanResources {
    <#
    .SYNOPSIS
        Plan terraform resource for specific addresses
    #>
    param([string[]]$Addresses)
    
    Write-Header "Terraform Plan Resource"
    
    Push-Location $script:WorkDir
    try {
        
        if ($script:DebugMode) {
            $env:TF_LOG_PROVIDER = $script:DebugLevel
            $env:TF_LOG_PATH = Join-Path $script:WorkDir "debug-terraform-plan.log"
        }
        
        # Build command arguments
        # Use platform-appropriate null device: NUL on Windows, /dev/null on Unix
        $nullDevice = if ($IsWindows -or ([System.Environment]::OSVersion.Platform -eq 'Win32NT')) { 'NUL' } else { '/dev/null' }
        $planArgs = @('plan', "-out=$nullDevice")
        foreach ($addr in $Addresses) {
            $planArgs += '-target'
            $planArgs += $addr
        }
        
        $process = Start-Process -FilePath 'terraform' -ArgumentList $planArgs -Wait -NoNewWindow -PassThru -RedirectStandardOutput 'plan_out.txt' -RedirectStandardError 'plan_err.txt'
        
        $stdout = Get-Content 'plan_out.txt' -Raw -ErrorAction SilentlyContinue
        $stderr = Get-Content 'plan_err.txt' -Raw -ErrorAction SilentlyContinue
        
        Remove-Item 'plan_out.txt', 'plan_err.txt' -Force -ErrorAction SilentlyContinue
        
        if ($stdout) {
            Write-Host $stdout
        }
        
        if ($process.ExitCode -ne 0) {
            Write-ErrorMessage "Terraform plan failed:"
            if ($stderr) {
                Write-ErrorMessage $stderr
            }
            return $false
        }
        
        Write-SuccessMessage "Terraform plan for $($Addresses -join ', ') completed successfully!"
        return $true
    }
    catch {
        Write-ErrorMessage "Error running terraform plan: $_"
        return $false
    }
    finally {
        Pop-Location
    }
}

function Show-TerraformUpdate {
    <#
    .SYNOPSIS
        Show terraform plan update
    #>
    param([bool]$Detail)
    
    Write-Header "Showing Terraform Plan Updates"
    
    # Check if plan output exists, create it if not
    if (-not $script:PlanOutput -or -not (Test-Path $script:PlanOutput)) {
        if (-not (Invoke-TerraformPlan)) {
            Write-ErrorMessage "Failed to create plan output file"
            return $false
        }
    }
    
    Push-Location $script:WorkDir
    try {
        
        $process = Start-Process -FilePath 'terraform' -ArgumentList 'show', '-json', $script:PlanOutput -Wait -NoNewWindow -PassThru -RedirectStandardOutput 'show_out.txt' -RedirectStandardError 'show_err.txt'
        
        $stdout = Get-Content 'show_out.txt' -Raw -ErrorAction SilentlyContinue
        $stderr = Get-Content 'show_err.txt' -Raw -ErrorAction SilentlyContinue
        
        Remove-Item 'show_out.txt', 'show_err.txt' -Force -ErrorAction SilentlyContinue
        
        if ($process.ExitCode -ne 0) {
            Write-ErrorMessage "Terraform show failed:"
            if ($stderr) {
                Write-ErrorMessage $stderr
            }
            return $false
        }
        
        # Parse JSON and categorize changes like Python
        $created = @()
        $updated = @()
        $deleted = @()
        $noOps = @()
        
        try {
            $data = $stdout | ConvertFrom-Json -Depth 100
            
            if (-not $data.resource_changes) {
                return $false
            }
            
            foreach ($change in $data.resource_changes) {
                if ($change.change -and $change.change.actions) {
                    $actions = $change.change.actions
                    if ($actions -contains 'create') {
                        $created += $change.address
                    }
                    elseif ($actions -contains 'update') {
                        $updated += $change.address
                    }
                    elseif ($actions -contains 'delete') {
                        $deleted += $change.address
                    }
                    elseif ($actions -contains 'no-op') {
                        $noOps += $change.address
                    }
                }
            }
            
            # Display categorized changes
            foreach ($r in $created) {
                Write-Status "Resource to be created: $r"
            }
            foreach ($r in $deleted) {
                Write-Status "Resource to be deleted: $r"
            }
            
            if ($Detail) {
                # Show detailed plan for updated resources
                Invoke-TerraformPlanResources -Addresses $updated
            }
            else {
                foreach ($r in $updated) {
                    Write-Status "Resource to be updated: $r"
                }
            }
            
            return $true
        }
        catch {
            Write-ErrorMessage "Failed to parse terraform show output: $_"
            return $false
        }
    }
    catch {
        Write-ErrorMessage "Error showing terraform state: $_"
        return $false
    }
    finally {
        Pop-Location
    }
}

function Invoke-TerraformApplyPlan {
    <#
    .SYNOPSIS
        Apply terraform resource
    #>
    
    Write-Header "Terraform Apply Resource"
    
    # Check if plan output exists, create it if not
    if (-not $script:PlanOutput -or -not (Test-Path $script:PlanOutput)) {
        if (-not (Invoke-TerraformPlan)) {
            Write-ErrorMessage "Failed to create plan output file"
            return $false
        }
    }
    
    Push-Location $script:WorkDir
    try {
        
        if ($script:DebugMode) {
            $env:TF_LOG_PROVIDER = $script:DebugLevel
            $env:TF_LOG_PATH = Join-Path $script:WorkDir "debug-terraform-apply.log"
        }
        
        $process = Start-Process -FilePath 'terraform' -ArgumentList 'apply', '-auto-approve', '-compact-warnings', $script:PlanOutput -Wait -NoNewWindow -PassThru -RedirectStandardOutput 'apply_out.txt' -RedirectStandardError 'apply_err.txt'
        
        $stdout = Get-Content 'apply_out.txt' -Raw -ErrorAction SilentlyContinue
        $stderr = Get-Content 'apply_err.txt' -Raw -ErrorAction SilentlyContinue
        
        Remove-Item 'apply_out.txt', 'apply_err.txt' -Force -ErrorAction SilentlyContinue
        
        if ($stdout) {
            Write-Host $stdout
        }
        
        if ($process.ExitCode -ne 0) {
            if ($stderr) {
                Write-ErrorMessage $stderr
            }
            return $false
        }
        
        Write-SuccessMessage "Terraform apply completed successfully!"
        
        # Clean up plan output file after successful apply
        if ($script:PlanOutput -and (Test-Path $script:PlanOutput)) {
            Remove-Item $script:PlanOutput -Force -ErrorAction SilentlyContinue
        }
        
        return $true
    }
    catch {
        Write-ErrorMessage "Error running terraform apply: $_"
        return $false
    }
    finally {
        Pop-Location
    }
}

function Test-TerraformConfiguration {
    <#
    .SYNOPSIS
        Validate generated terraform configuration
    #>
    
    Write-Header "Validating Terraform Configuration"
    
    Push-Location $script:WorkDir
    try {
        
        $terraformrcPath = Join-Path $script:WorkDir '.terraformrc'
        if (Test-Path $terraformrcPath) {
            $env:TF_CLI_CONFIG_FILE = $terraformrcPath
        }
        
        # Run terraform validate
        $process = Start-Process -FilePath 'terraform' -ArgumentList 'validate' -Wait -NoNewWindow -PassThru -RedirectStandardOutput 'validate_out.txt' -RedirectStandardError 'validate_err.txt'
        
        $stdout = Get-Content 'validate_out.txt' -Raw -ErrorAction SilentlyContinue
        $stderr = Get-Content 'validate_err.txt' -Raw -ErrorAction SilentlyContinue
        
        Remove-Item 'validate_out.txt', 'validate_err.txt' -Force -ErrorAction SilentlyContinue
        
        if ($process.ExitCode -eq 0) {
            Write-SuccessMessage "Terraform configuration is valid!"
            return $true
        }
        else {
            Write-ErrorMessage "Terraform validation failed:"
            if ($stderr) {
                Write-ErrorMessage $stderr
            }
            return $false
        }
    }
    catch {
        Write-ErrorMessage "Error running terraform validate: $_"
        return $false
    }
    finally {
        Pop-Location
    }
}

function Initialize-Credentials {
    <#
    .SYNOPSIS
        Setup credentials file
    #>
    
    Write-Header "Setting Up Credentials"
    
    $tfvarsPath = Join-Path $script:WorkDir 'terraform.tfvars'
    $examplePath = Join-Path $script:WorkDir 'terraform.tfvars.example'
    
    if (Test-Path $tfvarsPath) {
        Write-WarningMessage "terraform.tfvars already exists"
        return $true
    }
    
    if (-not (Test-Path $examplePath)) {
        Write-ErrorMessage "terraform.tfvars.example not found"
        return $false
    }
    
    try {
        Copy-Item -Path $examplePath -Destination $tfvarsPath -Force
        Write-SuccessMessage "Created $tfvarsPath"
        Write-Status "Please edit this file with your actual credentials"
        return $true
    }
    catch {
        Write-ErrorMessage "Error creating credentials file: $_"
        return $false
    }
}

function Initialize-TerraformSetup {
    <#
    .SYNOPSIS
        Complete terraform setup workflow
    #>
    
    # Check dependencies
    if (-not (Test-Dependencies)) {
        return $false
    }
    
    # Check credentials
    if (-not (Test-Credentials)) {
        return $false
    }
    
    # Create provider config
    if (-not (New-ProviderConfig)) {
        return $false
    }
    
    # Initialize terraform
    if (-not (Initialize-Terraform)) {
        return $false
    }
    
    Write-SuccessMessage "Terraform setup completed successfully!"
    return $true
}

function Invoke-TerraformList {
    <#
    .SYNOPSIS
        Main discovery and generation workflow

    .DESCRIPTION
        $Setup is replaceable so the offline tests can run the flow without
        provider setup.
    #>
    param([scriptblock]$Setup = { Initialize-TerraformSetup })
    
    Write-Header "SPA Resource Discovery and Management"
    
    # Show enhancement mode
    if ($script:QueryIndividualDetails) {
        Write-Status "Enhanced mode: Will query individual items for complete field data"
    }
    else {
        Write-Status "Quick mode: Using list data only (use without -q for enhanced mode)"
    }
    
    if (-not (Enter-WorkDirLock)) {
        return $false
    }
    try {
        return Invoke-ListGeneration -Setup $Setup
    }
    finally {
        Exit-WorkDirLock
    }
}

function Test-AnyTypeEnabled {
    foreach ($name in @('EnableApps', 'EnablePolicies', 'EnableSessionPolicies', 'EnableSecurityGroups', 'EnableRoutingDomains',
            'EnableHybridConfig', 'EnableTerminateAccess', 'EnableCertificates', 'EnableBrowserMode')) {
        if (Get-Variable -Name $name -Scope Script -ValueOnly) { return $true }
    }
    return $false
}

function Invoke-ListGeneration {
    <#
    .SYNOPSIS
        -List body; runs while Invoke-TerraformList holds the WorkDir lock
    #>
    param([scriptblock]$Setup)

    # -Apply applies a saved tfplan without re-planning, so a plan from an
    # earlier export must not survive any -List, successful or not.
    if (-not (Remove-FileVerified -Path $script:PlanOutput)) {
        return $false
    }
    Remove-StaleToolDirs
    if (-not (Restore-InterruptedPublish)) {
        return $false
    }

    $unchanged = 'spa_resources.tf, imports.tf and the terraform state were left unchanged'
    if (-not (Test-AnyTypeEnabled)) {
        Write-ErrorMessage "No resource type is enabled (check -Enable); $unchanged"
        return $false
    }

    if (-not (& $Setup)) {
        Write-ErrorMessage "Terraform setup failed, aborting workflow"
        return $false
    }

    # Discover resources
    if (-not (Test-IsTrue (Find-Resources))) {
        Write-ErrorMessage "Discovery failed; $unchanged"
        return $false
    }
    
    # Show in-memory data summary if in debug mode
    if ($script:DebugMode) {
        $memorySummary = Get-MemoryDataSummary
        Write-Status "In-memory data summary: $($memorySummary | ConvertTo-Json -Compress)"
    }
    
    # Generate into a staging directory; WorkDir changes only once every file
    # was written and spa_resources.tf passed the HCL syntax gate.
    $staging = $null
    $keepStaging = $false
    try {
        $staging = New-ToolScratchDir -Kind 'output'
        $script:OutputDir = $staging
        $generated = New-TerraformResources
        if (-not (Test-IsTrue $generated)) {
            Write-ErrorMessage "Generating spa_resources.tf / imports.tf failed (see errors above); $unchanged"
            return $false
        }

        $published = Publish-GeneratedFiles -From $staging
        if (-not $published.Ok) {
            if ($published.Restored) {
                Write-ErrorMessage "Publishing failed; $unchanged"
            }
            else {
                # Left unmarked with its journal: the sweep keeps it and the next -List retries the restore
                $keepStaging = $true
                Write-ErrorMessage "Publishing failed and not everything could be put back; the previous files and state (previous*) are in $staging"
            }
            return $false
        }
    }
    catch {
        Write-ErrorMessage "Generating spa_resources.tf / imports.tf failed: $_"
        return $false
    }
    finally {
        $script:OutputDir = $null
        if (-not $keepStaging) { Remove-ToolScratchDir -Path $staging }
    }
    
    # Generate summary
    $summary = Get-SummaryReport
    Write-Host $summary
    
    try {
        $summaryPath = Join-Path $script:WorkDir 'management_summary.md'
        Set-Content -Path $summaryPath -Value $summary -Encoding UTF8
        Write-SuccessMessage "Generated management_summary.md"
    }
    catch {
        Write-WarningMessage "Could not write summary file: $_"
    }
    
    Write-SuccessMessage "SPA resource management completed successfully!"
    Write-Status "Next steps:"
    Write-Status "  1. Review spa_resources.tf"
    Write-Status "  2. Run 'terraform validate' to verify configuration"
    Write-Status "  3. Run 'terraform plan' if needed"
    Write-Status "  4. Use 'terraform apply' to import resources and review changes"
    
    return $true
}

# =============================================================================
# INITIALIZATION FUNCTION
# =============================================================================

function Initialize-SPAManager {
    <#
    .SYNOPSIS
        Initialize the SPA Manager with provided parameters
    
    .DESCRIPTION
        This function initializes the SPA Manager class equivalent.
        It sets up the working directory, feature flags, and in-memory data structures.
        
        This script has been updated to use in-memory data structures instead of temporary JSON files
        to avoid character encoding issues (especially with newlines and special characters).
        
        Key features:
        - ResourceData hashtable stores all resource data in memory
        - Invoke-TerraformQuery stores data directly in memory instead of writing JSON files
        - Get-ResourceData replaces file loading for accessing stored data
        - No more temporary JSON files like temp_applications_data.json, etc.
    #>
    param(
        [string]$WorkDirectory,
        [string[]]$EnabledFeatures
    )
    
    # Set working directory
    if ([string]::IsNullOrEmpty($WorkDirectory) -or $WorkDirectory -eq '.') {
        $script:WorkDir = $PSScriptRoot
    }
    else {
        $script:WorkDir = $WorkDirectory
    }
    
    # Resolve to absolute path
    $script:WorkDir = (Resolve-Path $script:WorkDir -ErrorAction Stop).Path
    $script:MainDir = Split-Path $script:WorkDir -Parent
    
    # Initialize plan output path
    $script:PlanOutput = Join-Path $script:WorkDir 'tfplan'
    
    # Initialize used names tracker (hashtable used as a set)
    $script:UsedNames = @{}

    # Locals-block key tracker. Kept separate from $script:UsedNames so a locals
    # key and a resource name can never steal each other's slot.
    $script:UsedLocalNames = @{}

    # Shared-value catalogue for -ExtractLocals. Stays $null unless the switch is
    # given; every emitter treats $null as "emit literals exactly as before".
    $script:SharedCatalog = $null
    if ($null -eq $script:ExtractLocals) { $script:ExtractLocals = $false }

    # Initialize resource counts
    $script:ResourceCounts = @{
        applications            = 0
        security_groups         = 0
        access_policies         = 0
        session_policies        = 0
        certificates            = 0
        browser_modes           = 0
        routing_domains         = 0
        hybrid_configs          = 0
        terminate_machine_access = 0
        terminate_user_access   = 0
    }
    
    # Initialize in-memory data storage to replace temporary JSON files
    $script:ResourceData = @{
        applications            = @{}
        access_policies         = @{}
        session_policies        = @{}
        security_groups         = @{}
        routing_domains         = @{}
        certificates            = @{}
        browser_mode            = @{}
        hybrid_config           = @{}
        terminate_machine_access = @{}
        terminate_user_access   = @{}
    }
    
    # Set default feature flags (enable all by default)
    Set-AllFeatures -Value $true
    
    # Handle feature flag filtering based on enabled list
    if ($EnabledFeatures.Count -gt 0) {
        # Check each feature alias and enable only those specified
        $script:EnableApps = $false
        $script:EnablePolicies = $false
        $script:EnableRoutingDomains = $false
        $script:EnableBrowserMode = $false
        $script:EnableHybridConfig = $false
        $script:EnableCertificates = $false
        $script:EnableSecurityGroups = $false
        $script:EnableTerminateAccess = $false
        $script:EnableSessionPolicies = $false
        
        foreach ($feature in $EnabledFeatures) {
            $featureLower = $feature.ToLower()
            if ($featureLower -in $script:FeatureAliases['applications']) { $script:EnableApps = $true }
            if ($featureLower -in $script:FeatureAliases['access_policies']) { $script:EnablePolicies = $true }
            if ($featureLower -in $script:FeatureAliases['routing_domains']) { $script:EnableRoutingDomains = $true }
            if ($featureLower -in $script:FeatureAliases['browser_mode']) { $script:EnableBrowserMode = $true }
            if ($featureLower -in $script:FeatureAliases['hybrid_config']) { $script:EnableHybridConfig = $true }
            if ($featureLower -in $script:FeatureAliases['certificates']) { $script:EnableCertificates = $true }
            if ($featureLower -in $script:FeatureAliases['security_groups']) { $script:EnableSecurityGroups = $true }
            if ($featureLower -in $script:FeatureAliases['terminate_access']) { $script:EnableTerminateAccess = $true }
            if ($featureLower -in $script:FeatureAliases['session_policies']) { $script:EnableSessionPolicies = $true }
        }
    }
    
    Write-Status "SPA Manager initialized"
    Write-Status "Working directory: $($script:WorkDir)"
}

# =============================================================================
# MAIN ENTRY POINT
# =============================================================================

function Main {
    <#
    .SYNOPSIS
        Main entry point
    #>
    
    # Suppress env vars that can disrupt terraform invocations for the entire
    # lifetime of the script. Restored at the end of Main.
    $savedEnv = Save-TerraformEnv

    # Initialize manager
    try {
        Initialize-SPAManager -WorkDirectory $WorkDir -EnabledFeatures $Enable
    }
    catch {
        Write-ErrorMessage "Failed to initialize SPA Manager: $_"
        Restore-TerraformEnv -Saved $savedEnv
        exit 1
    }
    
    # Set debug/verbose modes from parameters
    $script:DebugMode = $DebugOutput.IsPresent
    $script:DebugLevel = $Level
    $script:VerboseMode = $VerboseOutput.IsPresent
    $script:LimitValue = $Limit
    $script:QueryIndividualDetails = -not $Quick.IsPresent
    $script:ExtractLocals = $ExtractLocals.IsPresent
    
    try {
        $success = $false
        
        # Handle specific operations based on parameter set
        if ($Validate) {
            $success = Invoke-WithWorkDirLock { Test-TerraformConfiguration }
        }
        elseif ($Plan) {
            $success = Invoke-WithWorkDirLock { Invoke-TerraformPlan }
        }
        elseif ($Update -or $UpdateDetail) {
            $success = Invoke-WithWorkDirLock { Show-TerraformUpdate -Detail ([bool]$UpdateDetail) }
        }
        elseif ($Apply) {
            $success = Invoke-WithWorkDirLock { Invoke-TerraformApplyPlan }
        }
        elseif ($Clean) {
            $success = Test-IsTrue (Remove-TempFiles)
        }
        elseif ($Setup) {
            $success = Initialize-TerraformSetup
        }
        elseif ($Test) {
            $success = Invoke-Tests
        }
        elseif ($List) {
            $success = Invoke-TerraformList
        }
        else {
            # No specific operation - show usage
            Get-Help $MyInvocation.MyCommand.Path -Detailed
            $success = $true
        }
        
        if ($success) {
            Restore-TerraformEnv -Saved $savedEnv
            exit 0
        }
        else {
            Restore-TerraformEnv -Saved $savedEnv
            exit 1
        }
    }
    catch {
        Write-ErrorMessage "Unexpected error: $_"
        if ($script:DebugMode) {
            Write-Host $_.ScriptStackTrace -ForegroundColor Red
        }
        Restore-TerraformEnv -Saved $savedEnv
        exit 1
    }
}

# Run main
Main
