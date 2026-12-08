from PIL import Image, ImageFilter
import sys,os,math
sp=sys.argv[1]; d='assets/apk_icons/'
a=Image.open(sp+'/g.png').convert('RGBA').getchannel('A'); a=a.crop(a.getbbox())
print(a.size)
old=Image.open(d+'adaptive_icon_foreground.png').convert('RGBA')
px=[(x+y,old.getpixel((x,y))) for x in range(0,512,3) for y in range(0,512,3) if old.getpixel((x,y))[3]==255]
px=[p for p in px if sum(p[1][:3])>560]; px.sort(key=lambda p:p[0])
av=lambda l:tuple(sum(p[1][i] for p in l)//len(l) for i in range(3))
n=len(px)//8; c0,c1=av(px[:n]),av(px[-n:]); print(c0,c1)
S=4; N=512*S
def reach(mask):
    w,h=mask.size; b=mask.resize((200,200*h//w)).load(); H=200*h//w
    return max(math.hypot(x-100,y-H/2)*w/200 for x in range(200) for y in range(H) if b[x,y]>128)
r=reach(a); k=0.373*N/r
g=a.resize((round(a.width*k),round(a.height*k)),Image.LANCZOS)
m=Image.new('L',(N,N),0); m.paste(g,((N-g.width)//2,(N-g.height)//2))
grad=Image.new('RGB',(N//8,N//8))
for x in range(N//8):
    for y in range(N//8):
        t=(x+y)/(N//4); grad.putpixel((x,y),tuple(round(c0[i]+(c1[i]-c0[i])*t) for i in range(3)))
grad=grad.resize((N,N),Image.BICUBIC)
letters=grad.convert('RGBA'); letters.putalpha(m)
sh=Image.new('L',(N,N),0); sh.paste(m,(6*S//2,6*S//2)); sh=sh.filter(ImageFilter.GaussianBlur(4*S)).point(lambda v:v*45//100)
shadow=Image.new('RGBA',(N,N),(0,0,0,0)); shadow.putalpha(sh)
fg=Image.alpha_composite(shadow,letters).resize((512,512),Image.LANCZOS)
fg.save(d+'adaptive_icon_foreground.png')
mono=Image.new('RGBA',(N,N),(255,255,255,255)); mono.putalpha(m); mono.resize((512,512),Image.LANCZOS).save(d+'adaptive_icon_monochrome.png')
bg=Image.open(d+'adaptive_icon_background.png').convert('RGBA')
al=Image.open(d+'app_launcher_icon.png').convert('RGBA').getchannel('A')
L=Image.open(d+'app_launcher_icon.png').convert('RGB')
q=[(x+y,L.getpixel((x,y))) for x in range(0,512,2) for y in range(0,512,2)]
q=[p for p in q if p[1][0]>245 and p[1][1]>200 and p[1][2]>130]; q.sort(key=lambda p:p[0]); n=len(q)//8
c0,c1=av(q[:n]),av(q[-n:]); print(c0,c1)
gr=Image.new('RGB',(512,512))
for x in range(512):
    for y in range(512):
        gr.putpixel((x,y),tuple(round(c0[i]+(c1[i]-c0[i])*(x+y)/1022) for i in range(3)))
lt=gr.convert('RGBA'); lt.putalpha(m.resize((512,512),Image.LANCZOS))
ic=Image.alpha_composite(Image.alpha_composite(bg,shadow.resize((512,512),Image.LANCZOS)),lt); ic.putalpha(al); ic.save(d+'app_launcher_icon.png'); print(m.resize((512,512)).getbbox())
