$PublicPluginStepVersions = @{
  # Version List order is important. Highest number to the right.
  'PluginRegistrationEnd' = @(1)
  'Start' = @(1)
  'DiscoveryStart' = @(1)
  'ContainerDiscoveryStart' = @(1)
  'BlockDiscoveryStart' = @(1)
  'TestDiscoveryStart' = @(1)
  'TestDiscoveryEnd' = @(1)
  'BlockDiscoveryEnd' = @(1)
  'ContainerDiscoveryEnd' = @(1)
  'DiscoveryEnd' = @(1)
  'RunStart' = @(1,2)
  'ContainerRunStart' = @(1)
  'OneTimeBlockSetupStart' = @(1)
  'EachBlockSetupStart' = @(1)
  'OneTimeTestSetupStart' = @(1)
  'EachTestSetupStart' = @(1)
  'EachTestTeardownEnd' = @(1)
  'OneTimeTestTeardownEnd' = @(1)
  'EachBlockTeardownEnd' = @(1)
  'OneTimeBlockTeardownEnd' = @(1)
  'ContainerRunEnd' = @(1)
  'RunEnd' = @(1)
  'End' = @(1)
}

$WriteScreenPluginName = 'WriteScreen'
$RspecObjectDecoratorPlugin = 'RSpecObjectDecoratorPlugin'
$TestDrivePluginName = 'TestDrive'
$TestRegistryPluginName = 'TestRegistry'
$MockPluginName = 'Mock'
$SkipRemainingOnFailurePluginName = 'SkipRemainingOnFailure'
$CoveragePluginName = 'Coverage'
$TestResultPluginName = 'TestResult'

$DefaultPluginNamesList = [System.Collections.Generic.List[string]]@(
  $WriteScreenPluginName,
  $RspecObjectDecoratorPlugin,
  $TestDrivePluginName,
  $TestRegistryPluginName,
  $MockPluginName,
  $SkipRemainingOnFailurePluginName,
  $CoveragePluginName,
  $TestResultPluginName
)

# Resolves the plugin names to register and places this list in
# PesterPreference.Run.RegisterPlugins in the configuration.
function Resolve-PluginConfiguration ([PesterConfiguration]$PesterPreference) {
  if ($PesterPreference.Run.EnablePluginFeature.Value -and (-not $PesterPreference.Run.AutoRegisterPlugins)) {
    return
  }

  # Calculate the default plugins to register
  $pluginList = [System.Collections.Generic.List[string]]::New($DefaultPluginNamesList)
  if (defined additionalPlugins) {
    foreach($p in @($script:additionalPlugins)) {
      if ($null -ne $p.Name) { $pluginList.Add($p.Name) }
    }
  }

  if (-Not ($PesterPreference.Run.EnablePluginFeature)) {
    $PesterPreference.Run.RegisterPlugins = $pluginList
    return
  }

  # Autodetect
  Get-Command -CommandType Function -ListImported -Name 'Register-PesterPlugin' -ErrorAction SilentlyContinue |
    ForEach-Object {
      $pluginList.Add($_.ModuleName)
    }

  $PesterPreference.Run.RegisterPlugins = $pluginList
}


function Get-PesterPluginSupport {
  [CmdletBinding()]

  $stepsCopy = @{}

  foreach($item in $PublicPluginStepVersions.Keys) {
    $stepsCopy[$item] = $PublicPluginStepVersions[$item].Clone()
  }

  [PSCustomObject]@{
    DefaultPlugins = [System.Collections.Generic.List[string]]::New($DefaultPluginNamesList)
    ReservedPluginNames = @(
      $WriteScreenPluginName,
      $RspecObjectDecoratorPlugin,
      $TestDrivePluginName,
      $TestRegistryPluginName,
      $MockPluginName,
      $SkipRemainingOnFailurePluginName,
      $CoveragePluginName,
      $TestResultPluginName
    )
    Steps = $stepsCopy
  }
}

function Register-PublicPlugin([String]$Name) {
  $mod = Get-Module -Name $Name -ErrorAction SilentlyContinue
  if ($null -eq $mod) {
    Write-PesterDebugMessage -Scope PluginCore "Plugin $Name is not imported. Attempting to import."
    Throw "TODO: Plugin $Name is not imported"
  }
  $Name = $mod.Name
  Write-PesterDebugMessage -Scope PluginCore "Public Plugin $Name is already imported."

  $pluginGetter = Get-Command "$Name\Register-PesterPlugin" -ErrorAction SilentlyContinue
  if ($null -eq $pluginGetter) {
    Throw "The Pester plugin module $name does not export a function called Register-PesterPlugin"
  }

  $publicPlugin = & $pluginGetter

  if (-not ($PublicPlugin -is [HashTable])) {
    Throw "The function Get-PesterPlugin in plugin $Name returned a $($PublicPlugin.GetType().ToString()) but expected a HashTable"
  }

  $adapted = New-PublicPluginAdapter -PublicPlugin $publicPlugin -Name $Name
  if ($null -ne $adapted) {
    Write-Output (New-PluginObject @adapted)
    Write-PesterHostMessage -ForegroundColor $ReportTheme.Discovery ($ReportStrings.PluginRegistered -f $Name)
  }

  foreach($step in $adapted.Configuration._ScriptBlocks.Keys) {
    Write-PesterDebugMessage -Scope PluginCore "Plugin $Name registered step $step@$($adapted.Configuration._ScriptBlockVersions[$step])"
  }
}

Function New-PublicPluginAdapter($PublicPlugin, $Name) {
  $adapter = @{
    "Name" = $Name
    "Configuration" = @{
      "_ScriptBlocks" = @{}
      "_ScriptBlockVersions" = @{}
    }
    "PublicModule" = $True
  }

  # Unfortunately the script block can only take $Context as the parameter, so in order to inject the additional
  # infomration we create a ScriptBlock with a String where we can template the information and then dynamically
  # generate the ScriptBlock once during registration.
  $ScriptBlockTemplate = 'param($Context);' + `
    'Invoke-PublicPluginStep -PluginName "#NAME#" -StepName "#STEPNAME#" -StepVersion #STEPVERSION# -PrivateContext $Context'

  foreach($key in $PublicPlugin.Keys) {
    $allowedVersions = $PublicPluginStepVersions[$key]
    if ($null -eq $allowedVersions) {
      Throw "Plugin $Name defines a step called $Key but expected one of $($PublicPluginStepVersions.Keys -join ", ")"
    }

    switch($PublicPlugin[$key]) {
      # If we're given just a ScriptBlock then assume the latest version
      { $_ -is [ScriptBlock] } {
        $adapter[$key] = $sb
        $adapter.Configuration._ScriptBlocks[$key] = $PublicPlugin[$key]
        $adapter.Configuration._ScriptBlockVersions[$key] = $allowedVersions[$allowedVersions.Count - 1]
        break
      }
      { $_ -is [HashTable] } {
        # Validate that all the keys are integers
        $versionHash = $PublicPlugin[$key]
        foreach($k in $versionHash.Keys) {
          if (-not ($k -is [Int])) {
            Throw "Plugin $Name defines a step called $Key with a version key of `"$k`" which is a $($k.GetType().ToString()). Expected an Integer."
          }
        }
        # Interect the two arrays of versions to find the largest one in common
        $commonVersion = $versionHash.Keys | Where-Object { $allowedVersions -contains $_ } | Sort-Object -Descending | Select-Object -First 1
        if ($null -eq $commonVersion) {
          Throw "Plugin $Name defines a step called $Key with no compatible versions. Expected at least one of [$($allowedVersions -join ", ")]."
        }

        if (-not($versionHash[$commonVersion] -is [ScriptBlock])) {
          Throw "Plugin $Name defines a step called $Key with version $commonVersion, but has an invalid value. Expected a ScriptBlock."
        }

        $test = $ScriptBlockTemplate.Replace("#NAME#", $Name).Replace("#STEPNAME#", $key).Replace("#STEPVERSION#", $commonVersion.ToString())
        $sb = [scriptblock]::Create($test)

        $adapter[$key] = $sb
        $adapter.Configuration._ScriptBlocks[$key] = $versionHash[$commonVersion]
        $adapter.Configuration._ScriptBlockVersions[$key] = $commonVersion
        break
      }
      Default {
        Throw "Plugin $Name defines a step called $Key with an invalid value. Expected either a ScriptBlock or a HashTable with pairs of <Integer> = <ScriptBlock>."
      }
    }
  }

  Write-Output $adapter
}

Function Invoke-PublicPluginStep($PluginName, $StepName, $StepVersion, $PrivateContext) {
  if (notDefined state) {
    Write-Warning "Invoke-PublicPluginStep is called without a Pester State"
    return
  }

  $pluginList = $state.Plugin
  # For very early steps it's possible for a Plugin to be called before the state has been setup correctly.
  # In that instance try and use the Plugins variable during the Invoke-Pester execution.
  #
  # Note - This isn't great and feels like a hack. But without _some_ kind of shared state or indexing we
  # need to use these internal variables.
  if ($null -eq $pluginList) {
    if (notDefined Plugins) {
      Write-Warning "Invoke-PublicPluginStep is called with an Pester State and missing Plugin list"
      return
    }
    $pluginList = $Plugins
  }

  # TODO: Do we care about type validations here?
  # i.e. Would $state ever not be a Pester State

  foreach($plugin in $pluginList) {
    if ($plugin.Name -eq $PluginName) {
      if (-not $Plugin.IsPublicModule) {
        Write-Warning "Plugin '$PluginName' is not a Public Plugin"
        return
      }

      $sb = $Plugin.Configuration._ScriptBlocks[$StepName]
      if ($null -eq $sb) {
        Write-Warning "Plugin '$PluginName' does not defined step '$StepName'"
        return
      }

      # TODO: Adapt the context

      # ... Call it
      $null = &$sb -Context $PrivateContext -StepName $StepName -StepVersion $StepVersion

      # TODO: Copy public context back into private

      return
    }
  }

  Write-Warning "Plugin '$PluginName' does not exist"
}
