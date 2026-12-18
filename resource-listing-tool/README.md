# SPA Resource Listing Tool

This tool discovers resources from the SPA service provider and generates Terraform configuration files that can be used to manage your SPA configuration with Infrastructure as Code.

## Features

- **Resource Discovery**: Automatically discovers existing SPA resources (applications, access policies, browser mode, etc.)
- **Enhanced Data Collection**: Queries individual items for complete field data (can be disabled with `-q` for faster operation)
- **Terraform Generation**: Creates ready-to-use Terraform configuration files
- **Clean Resource Blocks**: Automatically excludes read-only fields (IDs, timestamps, computed values) for cleaner configurations
- **Import Blocks**: Generates modern Terraform import blocks for configuration-driven imports
- **Shared Values**: `-ExtractLocals` hoists repeated resource locations and user/group identities into a `locals` block so they can be updated in one place
- **Configuration Management**: Provides a foundation for managing SPA resources with Terraform
- **Built-in Validation**: Integrated validation and testing capabilities
- **Cross-Platform**: PowerShell 7+ implementation works on Windows, macOS, and Linux
- **Zero External Dependencies**: No external tools required (except Terraform and PowerShell 7+)

## Quick Start

### Prerequisites

- **PowerShell 7+**: Required for the spa_manager.ps1 script

- **Terraform**: Required for resource management

  ```bash
  brew install terraform  # macOS
  ```

- **Valid SPA Credentials**: Either auth token or service principal credentials

### Step-by-Step Setup

1. **Initial Setup**

   ```powershell
   cd resource-listing-tool
   ./spa_manager.ps1 -Setup
   ```

2. **Configure Credentials**
   Edit the created `terraform.tfvars` file with your credentials:

   ```bash
   vim terraform.tfvars
   ```

   **For Service Principal Authentication (Recommended):**

   ```hcl
   customer_id   = "your-customer-id"
   client_id     = "your-client-id"
   client_secret = "your-client-secret"
   base_url      = "https://api.cloud.com/accessSecurity"
   ```

   **For Direct Token Authentication:**

   ```hcl
   customer_id = "your-customer-id"
   auth_token  = "your-auth-token"
   base_url    = "https://api.cloud.com/accessSecurity"
   ```

3. **Run Discovery**

   ```powershell
   ./spa_manager.ps1 -List
   ```

4. **Validate Configuration**

   ```powershell
   ./spa_manager.ps1 -Validate
   ```

5. **Import Existing Resources**

   ```bash
   # Initialize Terraform (if not already done)
   terraform init

   # Import existing resources using modern Terraform import blocks
   terraform apply
   ```

   Or use the new auto-generation feature:

   ```bash
   terraform plan -generate-config-out=generated.tf
   ```

6. **Verify Configuration**
   ```bash
   # Check the current state
   terraform plan
   ```

## Commands

### Setup

```powershell
./spa_manager.ps1 -Setup    # Create credentials file from example
```

### Discover and Generate

```powershell
# Standard discovery with enhanced data collection (queries individual items)
./spa_manager.ps1 -List            # Discover resources and generate Terraform files

# Quick discovery using list data only (faster but potentially incomplete field data)
./spa_manager.ps1 -List -Quick     # Use -Quick flag to disable individual item queries

# Hoist repeated users and resource locations into a locals block (see below)
./spa_manager.ps1 -List -ExtractLocals

./spa_manager.ps1 -DebugOutput     # Enable debug logging
./spa_manager.ps1 -VerboseOutput   # Enable verbose output
```

#### Shared Values (`-ExtractLocals`)

By default every value is written out literally, so the same resource-location UUID repeats in
every routing domain and application that uses it, and a user's directory tokens repeat in every
policy that scopes to them — twice each, once in `values` and again comma-joined in `metadata`.
Changing one of them means a find-and-replace across the whole file.

`-ExtractLocals` (alias `-el`) collects those repeated values into a `locals` block at the top of
`spa_resources.tf` and references them from the resource bodies:

```hcl
locals {
  resource_locations = {
    On_Prem_DC1 = {
      name = "On-Prem DC1"
      uuid = "11111111-1111-1111-1111-000000000001"
    }
  }

  users = {
    Alice_Smith = {
      name = "Alice Smith"
      tokens = [
        "OID:/azuread/00000000-0000-0000-0000-000000000001",
        "SID:/example.com/S-1-5-21-1111111111-2222222222-3333333333-1001",
      ]
    }
  }

  # Derived: do not edit — change `users` above instead.
  user_metadata = { for k, u in local.users : k => { (u.name) = join(",", u.tokens) } }
}

resource "citrixspa_routing_domain" "east" {
  location_ids = [local.resource_locations.On_Prem_DC1.uuid]
}
```

Rules referencing several identities use `concat(...)` / `merge(...)`. Because `user_metadata` is
derived from `users`, editing a user's tokens updates `values` and `metadata` together — they
cannot drift apart, which is the failure that breaks the SPA Console policy edit page.

The rewrite is plan-neutral: the generated config produces the same `terraform plan` as without the
flag. Anything the tool cannot prove it can reproduce exactly is left literal, so expect some rules
to stay inline — for example `values = ["Everyone"]`, rules with no `metadata`, rules whose tokens
do not appear in `values` contiguously and in order, and a resource-location UUID reported under
two different names or in two different letter cases (the tool warns for each one it leaves inline).

Only values used in **more than one place** are hoisted. A resource location referenced exactly
once stays inline — there is no second site an edit would have to reach, so a locals entry plus a
reference would be longer than the literal it replaced. This is expected output, not a fallback,
and the tool does not warn about it. A resource location the API only ever reports through a
routing domain has no name, so its entry carries just a `uuid` and is keyed `loc_<uuid>`;
applications, which need the name and UUID together, keep such a location inline.

#### Enhanced vs Quick Mode

- **Enhanced Mode (default)**: After getting the list of resources, the tool queries each individual item to get complete field data. This ensures all available fields are included in the generated Terraform configuration but takes longer.

- **Quick Mode (`-Quick` flag)**: Uses only the data from list queries, which is faster but may result in missing fields if the list API returns fewer fields than individual item queries.

### Testing and Validation

```powershell
./spa_manager.ps1 -Test       # Run basic functionality tests
./spa_manager.ps1 -Validate   # Validate generated Terraform configuration
```

### Cleanup

```powershell
./spa_manager.ps1 -Clean    # Remove temporary files and generated configurations
```

### Help

```powershell
Get-Help ./spa_manager.ps1    # Show usage information
```

## Generated Files

After running the tool, you'll get:

- **`spa_resources.tf`**: Complete Terraform configuration with resource definitions. With
  `-ExtractLocals`, it opens with a `locals` block holding the shared resource locations and
  user/group identities that the resources below reference.
- **`imports.tf`**: Modern Terraform import blocks for configuration-driven imports

### Example Files

- **`spa_resources.tf.example`**: Example of generated Terraform configuration

This example file shows what the tool generates and can help you understand the output format before running the actual discovery.

## Workflow

1. **Discovery**: The tool discovers your existing SPA resources
2. **Generation**: Creates Terraform configuration files based on discovered resources
3. **Testing**: Use `--test` to verify basic functionality
4. **Validation**: Use `--validate` to check generated files
5. **Import**: Use the generated Terraform import blocks to bring resources under Terraform management
6. **Management**: Use standard Terraform commands to manage your SPA configuration

## Resource Types Supported

The tool can discover and generate Terraform configuration for:

- **Applications**: All deployed applications in your SPA environment
- **Access Policies**: Access control policies with their configurations
- **Browser Mode**: Current browser mode configuration
- **Security Groups**: Security group configurations (requires specific names)
- **Routing Domains**: Routing domain configurations (requires specific FQDNs)
- **Certificates**: Certificate configurations
- **Terminate Machine Access**: Machine access termination settings

## Authentication

The tool supports two authentication methods:

1. **Direct Token Authentication**: Use a pre-generated bearer token
2. **Service Principal Authentication**: Use client ID and secret for OAuth2 flow

Edit `terraform.tfvars` to configure your preferred authentication method.

## Troubleshooting

### Authentication Issues

- Verify your credentials in `terraform.tfvars`
- Check network connectivity to SPA API
- Ensure you're using only one authentication method

### Missing Dependencies

- Install PowerShell 7+: Follow your platform's PowerShell installation guide
- Re-run the discovery script

### No Resources Found

- Verify you have resources in your SPA environment
- Check API permissions for your credentials
- Use `-DebugOutput` flag for detailed logging

### Import Failures

- Ensure Terraform is initialized: `terraform init`
- Check that resource IDs are correct
- Verify provider configuration matches your credentials

### Enhanced Query Issues

If individual item queries are failing:

- Use the `-Quick` flag to disable enhanced queries and fall back to list data only
- Check debug logs with `-DebugOutput` to see which individual queries are failing
- Verify API permissions allow querying individual items, not just lists
- Some resources may not support individual queries - the tool will fall back to list data automatically
- **Note**: Routing domains use FQDN for lookup (not ID/name like other resources)

### General Issues

1. **Check Credentials**: Ensure your `terraform.tfvars` has correct credentials
2. **Enable Debug**: Use `-DebugOutput` flag to see detailed logging
3. **Clean State**: Use `-Clean` to remove temporary files and start fresh
4. **Check Connectivity**: Verify network access to the SPA API endpoints
5. **Rate Limiting**: If you have many resources, the enhanced mode may hit API rate limits - use `-Quick` for faster operation

## Advanced Usage

- **Custom Resource Filtering**: Modify the script to filter specific resource types
- **Multiple Environments**: Run the tool in different directories for different environments
- **Configuration Customization**: Edit generated files to match your specific requirements
- **Integration**: Integrate with CI/CD pipelines for automated resource management

## Next Steps

After generating the Terraform configuration:

1. **Review Resources**: Check the generated `spa_resources.tf` for accuracy
2. **Import Resources**: Run `terraform apply` to import existing resources using the generated import blocks
3. **Verify State**: Use `terraform plan` to verify the current state matches your configuration
4. **Customize**: Modify the generated configuration as needed for your requirements
5. **Apply Changes**: Use `terraform apply` to manage your SPA configuration

## Enhancement Summary

The SPA resource listing tool has been enhanced to not only discover resources but also generate Terraform configuration files that can be used to manage SPA resources with Infrastructure as Code.

### Key Enhancements

#### 1. Terraform Configuration Generation

- **New Feature**: Automatically generates `spa_resources.tf` with complete Terraform resource definitions
- **Authentication Support**: Supports both auth token and service principal authentication methods
- **Resource Types**: Generates configurations for applications, access policies, and browser mode

#### 2. Import Script Generation

- **New Feature**: Automatically generates `import_resources.sh` script with import commands
- **Executable Script**: Ready-to-run script that imports existing resources into Terraform state
- **Resource Mapping**: Correctly maps resource IDs to Terraform resource names

#### 3. Enhanced Resource Discovery

- **JSON Storage**: Discovered resources are stored as JSON files for processing
- **Summary Generation**: Provides a summary of discovered resources
- **Error Handling**: Improved error handling for cases where resources aren't found

#### 4. Integrated Tools

- **Built-in Validation**: Integrated Terraform validation functionality
- **Built-in Testing**: Integrated basic functionality testing
- **Comprehensive Documentation**: All documentation consolidated in this file

### Benefits

1. **Time Saving**: Eliminates manual Terraform configuration creation
2. **Accuracy**: Reduces human error in resource configuration
3. **Consistency**: Ensures consistent naming and structure
4. **Automation**: Enables automated resource management workflows
5. **Integration**: Built-in validation and testing capabilities

### Usage Examples

#### Basic Usage

```powershell
./spa_manager.ps1 -List
```

#### With Testing and Validation

```powershell
./spa_manager.ps1 -Test
./spa_manager.ps1 -Validate
terraform apply  # Using the generated import blocks
terraform plan
```

#### With Debug

```powershell
./spa_manager.ps1 -DebugOutput
```

## Files in this Directory

- **`spa_manager.ps1`**: Main PowerShell script with complete functionality
- **`terraform.tfvars.example`**: Template for credentials configuration
- **`spa_resources.tf`**: Generated Terraform resource configuration (created by script)
- **`imports.tf`**: Generated Terraform import blocks (created by script)
- **`spa_resources.tf.example`**: Example of generated Terraform configuration
- **`README.md`**: This comprehensive documentation file

## Prerequisites

- Valid SPA/Citrix Cloud credentials
- Terraform installed
- PowerShell 7+
- Go compiler (for building the provider)

## What It Does

The script will:

1. Build and install the SPA Terraform provider (if needed)
2. Create a clean Terraform configuration
3. Initialize Terraform in this directory
4. Query the SPA API for:
   - Applications list (with optional individual item details)
   - Access policies list (with optional individual item details)
   - Security groups (with optional individual item details)
   - Routing domains (with optional individual item details)
   - Browser mode configuration
   - Hybrid configuration
   - Last activity information
5. Generate Terraform configuration files with complete field data
6. Generate cross-platform Python import script
7. Display results in a user-friendly format
8. Clean up temporary files

## Performance Considerations

The Python implementation provides significant performance improvements:

- **3-4x faster execution** (3-5 seconds vs 15-20 seconds) in quick mode
- **Enhanced data quality** in standard mode (individual queries ensure complete field data)
- **Zero external dependencies** (no jq, awk, or other tools required)
- **Cross-platform compatibility** (Windows, macOS, Linux)
- **Better error handling** and user feedback

### When to Use Each Mode

- **Enhanced Mode (default)**: Use when you need complete and accurate field data for all resources. This is recommended for production use where you want to ensure all available fields are captured in your Terraform configuration.

- **Quick Mode (`-q` flag)**: Use when you have many resources and need faster discovery, or when you're doing initial exploration and don't need complete field data immediately.

## Debug Mode

When run with `--debug`, the script:

- Enables Terraform debug logging
- Creates a `resource-listing-debug.log` file
- Shows detailed API requests and responses

## Isolation

This tool runs in complete isolation from other Terraform files in the parent directory, preventing conflicts and ensuring clean execution.

Discovery queries run in a temporary directory inside the working directory (`.spa-discovery-*`,
removed when discovery ends) that holds only a copy of `provider.tf` and the current query, with its
own state. Your `terraform.tfvars` / `*.auto.tfvars` (hidden ones too) are passed by path, and the provider is reused
from the working directory's `terraform init`. A previous run's `spa_resources.tf` / `imports.tf`,
other `.tf` files, your state, the selected workspace and the backend are never used by a query.
Variable files are passed in Terraform's load order, and a relative `TF_CLI_CONFIG_FILE` /
`TF_PLUGIN_CACHE_DIR` is resolved against the working directory. Queries never prompt for input
(`-input=false`). The working directory's own `terraform init` still runs first, so a `.tf` file there
that does not parse (for example a hand-broken `spa_resources.tf`) fails `-List`; fix or delete it.

`-List` always deletes the saved `tfplan` first, because `-Apply` applies it without re-planning.
Generated files are written to a staging directory (`.spa-output-*`) and moved into place only when
everything succeeded. Together with them, the state of the selected workspace (`terraform.tfstate`
for `default`, `terraform.tfstate.d/<name>/terraform.tfstate` otherwise) is removed, so a following
`-Apply` cannot plan against state that describes the old output. This is all or nothing: if any
file cannot be replaced, the previous files and state are put back. If `-List` is killed while
replacing them, the next `-List` restores them from the `.spa-output-*` directory (which is kept for
that), and `-Plan`, `-Apply`, `-Validate` and `-Update` refuse to run until it has. Other workspaces, backups and
copies are not touched. With a non-local backend, the state is not changed and a warning is printed.

`-List` fails (exit 1) and leaves `spa_resources.tf`, `imports.tf` and the state unchanged if any
enabled resource type cannot be read, if no resource type is enabled, if generation fails, or if
the old state cannot be removed. A scratch directory left by an interrupted run is removed by the
next `-List` or by `-Clean`; `-Clean` first restores a half-published `-List`, so a named
workspace's previous state is not lost; if that restore fails, `-Clean` deletes nothing and fails.
`-List`, `-Clean`, `-Plan`, `-Apply`, `-Update` and `-Validate` take a per-directory lock
(`.spa-manager.lock`), so only one of them runs at a time; another one fails immediately without
changing anything. In enhanced mode, an item whose detail query fails keeps its list data
(shown with `-DebugOutput`).
