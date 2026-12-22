// SPDX-License-Identifier: GPL-3.0-or-later
// File descriptor only, never takes a user path or opens device nodes.
#include "Media.h"
#include <stdlib.h>
#include <stdio.h>
#include <unistd.h>
#include <sys/stat.h>
#include <sys/mount.h>
#include <sys/file.h>
#include <string.h>
#include <stdbool.h>
#include <fcntl.h>
#include <limits.h>
#include <errno.h>
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/IOBSD.h>
extern uint32_t HuaiFatLayout(uint32_t,uint32_t,uint32_t,unsigned char*,uint32_t);
static uint32_t u32(const unsigned char *p){uint32_t n;memcpy(&n,p,4);return n;}
static uint16_t u16(const unsigned char *p){uint16_t n;memcpy(&n,p,2);return n;}
static int exact_write(int f,const void *p,size_t n,off_t off){return pwrite(f,p,n,off)==(ssize_t)n;}
static int exact_read(int f,void *p,size_t n,off_t off){return pread(f,p,n,off)==(ssize_t)n;}
int exercise_fat32(int64_t size,int fault,int64_t *free_bytes,int *cluster_bytes){
    const int64_t start=1048576, length=size-2*start;
    if(size<(96LL<<20)||size>(1LL<<40)||size%512)return 10;
    char root[PATH_MAX],path[PATH_MAX];
    if(!confstr(_CS_DARWIN_USER_TEMP_DIR,root,sizeof(root)))return 11;
    int n=snprintf(path,sizeof(path),"%s/HuaiDJ-image.XXXXXX",root);
    if(n<0||n>=sizeof(path))return 11;
    int fd=mkstemp(path);if(fd<0)return 11;
    if(unlink(path)){close(fd);return 11;}
    int rc=12;
    struct statfs fs;struct stat st;
    if(fstatfs(fd,&fs)||!(fs.f_flags&MNT_LOCAL)||strcmp(fs.f_fstypename,"apfs")||fstat(fd,&st)||!S_ISREG(st.st_mode))goto done;
    rc=13;
    if(fault==1||flock(fd,LOCK_EX|LOCK_NB))goto done;
    if(ftruncate(fd,4*start)||fstat(fd,&st)||st.st_blocks>1024||ftruncate(fd,size)||fstat(fd,&st)||st.st_blocks>1024)goto done;
    unsigned char h[1536],sector[512]={0},b[512];
    uint32_t area=HuaiFatLayout((uint32_t)(length/512),2048,arc4random()|1,h,sizeof(h));
    rc=14;if(!area||u32(h+32)*512ULL!=length||h[510]!=0x55||h[511]!=0xaa||u16(h+11)!=512||h[16]!=2)goto done;
    uint32_t res=u16(h+14),fat=u32(h+36),spc=h[13];
    if(!spc||res+fat*2+spc!=area||area*512ULL>=length)goto done;
    uint32_t count=(u32(h+32)-res-2*fat)/spc;
    if(count<65536||count+2>128ULL*fat||u32(h+512+488)!=count-1||u32(h+1032)!=0x0fffffff)goto done;
    // In a freshly created sparse image the unused FAT and root sectors are already zero.
    rc=15;sector[447]=32;sector[448]=33;sector[450]=12;sector[451]=254;sector[452]=sector[453]=255;
    sector[510]=85;sector[511]=170;memcpy(sector+454,h+28,4);memcpy(sector+458,h+32,4);
    if(!exact_write(fd,sector,512,0)||!exact_write(fd,sector,512,start+length))goto done;
    uint32_t at[6]={res,res+fat,1,7,6,0};
    int what[6]={2,2,1,1,0,0};
    for(int i=0;i<6;i++){
       size_t bytes=fault==2&&i==1?511:512;
       if(!exact_write(fd,h+what[i]*512,bytes,start+(int64_t)at[i]*512)||bytes!=512)goto done;
    }
    rc=16;if(fsync(fd))goto done;
    for(int i=0;i<6;i++){
       if(!exact_read(fd,b,512,start+(int64_t)at[i]*512))goto done;
       if(fault==3)b[1]^=1;
       if(memcmp(b,h+what[i]*512,512))goto done;
    }
    if(!exact_read(fd,b,512,start+length)||memcmp(sector,b,512)||!exact_read(fd,b,512,0)||memcmp(sector,b,512))goto done;
    memset(sector,0,512);
    if(!exact_read(fd,b,512,start+(area-spc)*512ULL)||memcmp(sector,b,512))goto done;
    *cluster_bytes=spc*512;*free_bytes=(count-1)*(int64_t)*cluster_bytes;rc=0;
done:
    close(fd);return rc;
}

#if defined(FAKE_ONLY)
int io_snapshot(const char *bsd,uint64_t *mid,uint64_t *r,uint64_t *w){return 0;}
#else
// A device-specific registry lookup. No system-wide inventory here.
int io_snapshot(const char *bsd,uint64_t *mid,uint64_t *r,uint64_t *w){
    io_registry_entry_t node=IOServiceGetMatchingService(kIOMainPortDefault,IOBSDNameMatching(kIOMainPortDefault,0,bsd));
    if(!node)return 0;
    int ok=0;
    if(IORegistryEntryGetRegistryEntryID(node,mid)!=KERN_SUCCESS||!*mid)goto done;
    for(int i=0;i<10;i++){
        if(IOObjectConformsTo(node,"IOBlockStorageDriver")){
            CFTypeRef stats=IORegistryEntryCreateCFProperty(node,CFSTR("Statistics"),kCFAllocatorDefault,0);
            if(stats && CFGetTypeID(stats)==CFDictionaryGetTypeID()){
                CFTypeRef rd=CFDictionaryGetValue(stats,CFSTR("Operations (Read)"));
                CFTypeRef wr=CFDictionaryGetValue(stats,CFSTR("Operations (Write)"));
                if(rd&&wr&&CFGetTypeID(rd)==CFNumberGetTypeID()&&CFGetTypeID(wr)==CFNumberGetTypeID())
                    ok=CFNumberGetValue(rd,kCFNumberSInt64Type,r)&&CFNumberGetValue(wr,kCFNumberSInt64Type,w);
            }
            if(stats)CFRelease(stats);break;
        }
        io_registry_entry_t parent;
        if(IORegistryEntryGetParentEntry(node,kIOServicePlane,&parent)!=KERN_SUCCESS)break;
        IOObjectRelease(node);node=parent;
    }
done:
    IOObjectRelease(node);return ok;
}
#endif
