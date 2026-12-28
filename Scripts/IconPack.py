import pathlib,struct
data=b''
for n,code in [(16,'icp4'),(32,'icp5'),(128,'ic07'),(256,'ic08'),(512,'ic09'),(1024,'ic10'),(64,'icp6')]:
    name=f'icon_{n}x{n}' if n not in (64,1024) else f'icon_{n//2}x{n//2}@2x'
    png=pathlib.Path('.build/AppIcon.iconset/'+name+'.png').read_bytes()
    data+=code.encode()+struct.pack('>I',len(png)+8)+png
pathlib.Path('Resources/AppIcon.icns').write_bytes(b'icns'+struct.pack('>I',len(data)+8)+data)
