from pathlib import Path
src=sorted(Path("Sources").glob("*.swift"))
out=[]
def key(n):return f'{n:024X}'
def obj(n,s):out.append(f'{key(n)} = {{ {s} }};')
def arr(numbers):return '('+''.join(key(i)+', ' for i in numbers)+')'
obj(1,f'isa = PBXProject; buildConfigurationList = {key(7)}; compatibilityVersion = "Xcode 14.0"; developmentRegion = fr; knownRegions = (fr, Base); mainGroup = {key(2)}; productRefGroup = {key(3)}; projectDirPath = ""; projectRoot = ""; targets = {arr([4])};')
obj(2,f'isa = PBXGroup; children = {arr([20+i for i in range(len(src))]+[13,14,3])}; sourceTree = "<group>";')
obj(3,f'isa = PBXGroup; children = {arr([5])}; name = Products; sourceTree = "<group>";')
obj(4,f'isa = PBXNativeTarget; buildConfigurationList = {key(8)}; buildPhases = {arr([6,15])}; buildRules = (); dependencies = (); name = AppleBackupManager; productName = "Apple Backup Manager"; productReference = {key(5)}; productType = "com.apple.product-type.application";')
obj(5,'isa = PBXFileReference; explicitFileType = wrapper.application; path = "Apple Backup Manager.app"; sourceTree = BUILT_PRODUCTS_DIR;')
obj(6,f'isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = {arr([40+i for i in range(len(src))])}; runOnlyForDeploymentPostprocessing = 0;')
for idx in range(2):
 obj(7+idx,f'isa = XCConfigurationList; buildConfigurations = {arr([9+2*idx,10+2*idx])}; defaultConfigurationIsVisible = 0; defaultConfigurationName = Release;')
 for i,name in enumerate(['Debug','Release']):
  opt='-O' if i else '-Onone'
  props='SDKROOT = macosx; ARCHS = arm64; MACOSX_DEPLOYMENT_TARGET = 14.0; SWIFT_VERSION = 5.0;' if not idx else f'PRODUCT_NAME = "Apple Backup Manager"; EXECUTABLE_NAME = BackupManager; PRODUCT_BUNDLE_IDENTIFIER = fr.local.AppleBackupManager; GENERATE_INFOPLIST_FILE = NO; INFOPLIST_FILE = Resources/Info.plist; SWIFT_OPTIMIZATION_LEVEL = "{opt}"; CODE_SIGN_IDENTITY = "-"; CODE_SIGN_STYLE = Manual; ENABLE_APP_SANDBOX = NO;'
  obj(9+2*idx+i,'isa = XCBuildConfiguration; buildSettings = { '+props+' }; name = '+name+';')
obj(13,'isa = PBXFileReference; lastKnownFileType = text.plist.xml; path = Resources/Info.plist; sourceTree = "<group>";')
obj(14,'isa = PBXFileReference; lastKnownFileType = image.icns; path = Resources/AppIcon.icns; sourceTree = "<group>";')
obj(15,f'isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = {arr([16])}; runOnlyForDeploymentPostprocessing = 0;')
obj(16,f'isa = PBXBuildFile; fileRef = {key(14)};')
for i,p in enumerate(src):
 obj(i+20,'isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "'+str(p)+'"; sourceTree = "<group>";')
 obj(i+40,f'isa = PBXBuildFile; fileRef = {key(i+20)};')
Path("AppleBackupManager.xcodeproj/project.pbxproj").write_text('// !$*UTF8*$!\n{ archiveVersion = 1; classes = {}; objectVersion = 56; objects = {\n'+'\n'.join(out)+'\n}; rootObject = '+key(1)+'; }\n')
