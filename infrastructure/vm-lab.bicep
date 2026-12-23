targetScope = 'resourceGroup'

param location string
@minLength(10)
@maxLength(10)
param prefix string
@allowed(['Windows', 'Linux'])
param osType string
param runId string
param scenarioId string
param expiresAt string
@minLength(4)
@maxLength(4)
param shutdownTimeUtc string
@secure()
param adminPassword string
param adminUsername string = 'forgeadmin'

var tags = {
  ManagedBy: 'SentinelForgeInfrastructure'
  ForgeRunId: runId
  ForgeScenario: scenarioId
  ExpiresAt: expiresAt
}

resource nsg 'Microsoft.Network/networkSecurityGroups@2024-05-01' = {
  name: format('{0}-nsg', prefix)
  location: location
  tags: tags
  properties: {
    securityRules: [
      {
        name: 'DenyAllInbound'
        properties: {
          priority: 100
          access: 'Deny'
          direction: 'Inbound'
          protocol: '*'
          sourceAddressPrefix: '*'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: '*'
        }
      }
    ]
  }
}

resource vnet 'Microsoft.Network/virtualNetworks@2024-05-01' = {
  name: format('{0}-vnet', prefix)
  location: location
  tags: tags
  properties: {
    addressSpace: { addressPrefixes: ['10.79.0.0/24'] }
    subnets: [
      {
        name: 'simulation'
        properties: {
          addressPrefix: '10.79.0.0/26'
          defaultOutboundAccess: false
          networkSecurityGroup: { id: nsg.id }
        }
      }
    ]
  }
}

// Explicit outbound access for the Azure VM Agent; inbound ports remain denied.
resource publicIp 'Microsoft.Network/publicIPAddresses@2024-05-01' = {
  name: format('{0}-pip', prefix)
  location: location
  tags: tags
  sku: { name: 'Standard' }
  properties: { publicIPAllocationMethod: 'Static' }
}

resource nic 'Microsoft.Network/networkInterfaces@2024-05-01' = {
  name: format('{0}-nic', prefix)
  location: location
  tags: tags
  properties: {
    ipConfigurations: [
      {
        name: 'primary'
        properties: {
          privateIPAllocationMethod: 'Dynamic'
          subnet: { id: resourceId('Microsoft.Network/virtualNetworks/subnets', vnet.name, 'simulation') }
          publicIPAddress: { id: publicIp.id }
        }
      }
    ]
  }
}

resource vm 'Microsoft.Compute/virtualMachines@2024-11-01' = {
  name: prefix
  location: location
  tags: tags
  properties: {
    hardwareProfile: { vmSize: 'Standard_B2s' }
    storageProfile: {
      imageReference: osType == 'Windows' ? {
        publisher: 'MicrosoftWindowsServer'
        offer: 'WindowsServer'
        sku: '2022-datacenter-g2'
        version: 'latest'
      } : {
        publisher: 'Canonical'
        offer: 'ubuntu-24_04-lts'
        sku: 'server'
        version: 'latest'
      }
      osDisk: {
        name: format('{0}-os', prefix)
        createOption: 'FromImage'
        deleteOption: 'Detach'
        diskSizeGB: 128
        managedDisk: { storageAccountType: 'StandardSSD_LRS' }
      }
    }
    osProfile: {
      computerName: prefix
      adminUsername: adminUsername
      adminPassword: adminPassword
      windowsConfiguration: osType == 'Windows' ? {
        provisionVMAgent: true
        enableAutomaticUpdates: true
      } : null
      linuxConfiguration: osType == 'Linux' ? {
        provisionVMAgent: true
        disablePasswordAuthentication: false
      } : null
    }
    networkProfile: { networkInterfaces: [{ id: nic.id, properties: { deleteOption: 'Detach' } }] }
    diagnosticsProfile: { bootDiagnostics: { enabled: false } }
  }
}

resource shutdown 'Microsoft.DevTestLab/schedules@2018-09-15' = {
  name: format('shutdown-computevm-{0}', prefix)
  location: location
  tags: tags
  properties: {
    status: 'Enabled'
    taskType: 'ComputeVmShutdownTask'
    dailyRecurrence: { time: shutdownTimeUtc }
    timeZoneId: 'UTC'
    targetResourceId: vm.id
    notificationSettings: { status: 'Disabled' }
  }
}

output vmResourceId string = vm.id
