"""Generate the two checked-in Xcode projects with no third-party generator."""
from pathlib import Path
import hashlib
import json
import plistlib

ROOT = Path(__file__).resolve().parents[1]


def project(base, name, seed):
    dest = base / (name + ".xcodeproj")
    schemes = dest / "xcshareddata/xcschemes"
    schemes.mkdir(parents=True, exist_ok=True)
    objects = {}

    def ref(label):
        return hashlib.sha256((name + "/" + label).encode()).hexdigest()[:24].upper()

    def add(label, isa, **fields):
        objects[ref(label)] = dict(isa=isa, **fields)
        return ref(label)

    def file(path, kind):
        item = add(path, "PBXFileReference", path=path, lastKnownFileType=kind, sourceTree="<group>")
        children.append(item)
        return add("build:" + path, "PBXBuildFile", fileRef=item)

    children, resources, frameworks, deps, packages = [], [], [], [], []
    if seed:
        sources = [file("main.c", "sourcecode.c.c")]
    else:
        sources = [file(p.relative_to(base).as_posix(), "sourcecode.swift")
                   for d in ("App", "Core", "DesignSystem", "Features", "Models", "Services")
                   for p in sorted((base / d).rglob("*.swift"))]
        resources.append(file("Resources/Assets.xcassets", "folder.assetcatalog"))
        resources.append(file("Docs/ZIPFoundation.txt", "text"))
        for table in ("Localizable.strings", "InfoPlist.strings"):
            variants = [add(lang + table, "PBXFileReference", name=lang, path=f"Resources/{lang}.lproj/{table}",
                            lastKnownFileType="text.plist.strings", sourceTree="<group>") for lang in ("en", "fr")]
            group = add(table, "PBXVariantGroup", children=variants, name=table, sourceTree="<group>")
            children.append(group)
            resources.append(add(table + "file", "PBXBuildFile", fileRef=group))
        package = add("zip", "XCRemoteSwiftPackageReference",
                      repositoryURL="https://github.com/weichsel/ZIPFoundation.git",
                      requirement={"kind": "exactVersion", "version": "0.9.20"})
        packages.append(package)
        dep = add("zip-product", "XCSwiftPackageProductDependency", package=package, productName="ZIPFoundation")
        deps.append(dep)
        frameworks.append(add("zip-framework", "PBXBuildFile", productRef=dep))

    product = add("app", "PBXFileReference", explicitFileType="wrapper.application", includeInIndex=0,
                  path=name+".app", sourceTree="BUILT_PRODUCTS_DIR")
    products = add("products", "PBXGroup", children=[product], name="Products", sourceTree="<group>")
    group = add("group", "PBXGroup", children=children+[products], sourceTree="<group>")
    phases = [add(kind, "PBX"+kind+"BuildPhase", buildActionMask=2147483647, files=items,
                  runOnlyForDeploymentPostprocessing=0)
              for kind, items in (("Sources", sources), ("Frameworks", frameworks), ("Resources", resources))]

    def configs(target):
        ids = []
        for config in ("Debug", "Release"):
            settings = dict(SDKROOT="iphoneos", IPHONEOS_DEPLOYMENT_TARGET="26.0",
                            CLANG_ENABLE_MODULES="YES", SWIFT_VERSION="6.0",
                            SWIFT_OPTIMIZATION_LEVEL="-Onone" if config == "Debug" else "-O",
                            DEBUG_INFORMATION_FORMAT="dwarf" if config == "Debug" else "dwarf-with-dsym",
                            ENABLE_USER_SCRIPT_SANDBOXING="YES")
            if target:
                settings = dict(CODE_SIGN_STYLE="Automatic", PRODUCT_NAME=name,
                                PRODUCT_BUNDLE_IDENTIFIER="app.lunastore."+name.lower(),
                                TARGETED_DEVICE_FAMILY="1", SUPPORTED_PLATFORMS="iphoneos iphonesimulator",
                                GENERATE_INFOPLIST_FILE="YES", MARKETING_VERSION="2.0", CURRENT_PROJECT_VERSION="1")
                if not seed:
                    settings.update(INFOPLIST_FILE="Resources/Info.plist", ASSETCATALOG_COMPILER_APPICON_NAME="AppIcon",
                                    INFOPLIST_KEY_UILaunchScreen_Generation="YES",
                                    INFOPLIST_KEY_UIApplicationSceneManifest_Generation="YES",
                                    INFOPLIST_KEY_UISupportedInterfaceOrientations_iPhone="UIInterfaceOrientationPortrait",
                                    SWIFT_STRICT_CONCURRENCY="complete")
            ids.append(add(config + str(target), "XCBuildConfiguration", buildSettings=settings, name=config))
        return add("configs" + str(target), "XCConfigurationList", buildConfigurations=ids,
                   defaultConfigurationIsVisible=0, defaultConfigurationName="Release")

    target = add("target", "PBXNativeTarget", buildConfigurationList=configs(True), buildPhases=phases,
                 buildRules=[], dependencies=[], name=name, packageProductDependencies=deps,
                 productName=name, productReference=product, productType="com.apple.product-type.application")
    root = add("project", "PBXProject", buildConfigurationList=configs(False), compatibilityVersion="Xcode 14.0",
               developmentRegion="en", knownRegions=["en", "fr", "Base"], mainGroup=group, projectDirPath="",
               productRefGroup=products, projectRoot="", packageReferences=packages, targets=[target],
               attributes={"LastUpgradeCheck": "2600", "BuildIndependentTargetsInParallel": "YES"})

    def encode(v, depth=0):
        if isinstance(v, dict):
            return "{\n"+"".join("\t"*(depth+1)+k+" = "+encode(a, depth+1)+";\n" for k, a in v.items())+"\t"*depth+"}"
        if isinstance(v, list):
            return "("+", ".join(encode(a, depth) for a in v)+")"
        if isinstance(v, str) and (v in objects or v.isalnum()):
            return v
        return json.dumps(v)
    output = dict(archiveVersion=1, classes={}, objectVersion=56, objects=objects, rootObject=root)
    (dest/"project.pbxproj").write_text("// !$*UTF8*$!\n"+encode(output)+"\n", encoding="utf-8")
    runnable = f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{target}" BuildableName="{name}.app" BlueprintName="{name}" ReferencedContainer="container:{name}.xcodeproj"/>'
    (schemes/(name+".xcscheme")).write_text(f"""<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="2600" version="1.7">
  <BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES">
    <BuildActionEntries>
      <BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">
        {runnable}
      </BuildActionEntry>
    </BuildActionEntries>
  </BuildAction>
  <TestAction buildConfiguration="Debug"/>
  <LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.DebuggerFoundation.Launcher.LLDB" launchStyle="0">
    <BuildableProductRunnable runnableDebuggingMode="0">{runnable}</BuildableProductRunnable>
  </LaunchAction>
  <ProfileAction buildConfiguration="Release"/>
  <AnalyzeAction buildConfiguration="Debug"/>
  <ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/>
</Scheme>
""", encoding="utf-8")


if __name__ == "__main__":
    project(ROOT, "LunaStore", False)
    project(ROOT / "Companion", "Seed", True)
    (ROOT / "Resources/Info.plist").write_bytes(plistlib.dumps({
        "BGTaskSchedulerPermittedIdentifiers": ["$(PRODUCT_BUNDLE_IDENTIFIER).refresh"],
        "UIBackgroundModes": ["fetch"],
        "LSApplicationQueriesSchemes": ["localdevvpn"],
        "NSCameraUsageDescription": "Scan the private pairing QR code on your computer.",
        "NSLocalNetworkUsageDescription": "Connect to your paired computer and test local developer services.",
        "NSAppTransportSecurity": {"NSAllowsLocalNetworking": True},
        "UIRequiredDeviceCapabilities": ["arm64"],
        # "Open with LunaStore" for IPA files in Files and share sheets.
        "CFBundleDocumentTypes": [{"CFBundleTypeName": "IPA", "CFBundleTypeRole": "Viewer",
                                   "LSHandlerRank": "Alternate", "LSItemContentTypes": ["com.apple.itunes.ipa"]}],
        "UTImportedTypeDeclarations": [{"UTTypeIdentifier": "com.apple.itunes.ipa", "UTTypeDescription": "IPA",
                                        "UTTypeConformsTo": ["public.data"],
                                        "UTTypeTagSpecification": {"public.filename-extension": ["ipa"]}}],
        "LSSupportsOpeningDocumentsInPlace": False
    }))
