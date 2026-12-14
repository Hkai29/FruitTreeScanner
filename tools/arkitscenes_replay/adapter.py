"""Offline ARKitScenes raw adapter; pipe stdout only to the local replay process."""
import sys
from pathlib import Path
import numpy as np
from PIL import Image
from scipy.spatial.transform import Rotation

def frames(root, start=0):
    poses = np.loadtxt(root/'lowres_wide.traj', ndmin=2)
    if poses.shape[1] != 7 or not np.isfinite(poses).all() or not (np.diff(poses[:,0]) > 0).all():
        raise ValueError('invalid trajectory')
    if len({f'{t:.3f}' for t in poses[:,0]}) != len(poses) or not 0 <= start < len(poses):
        raise ValueError('duplicate ms key or invalid start')
    last = -np.inf
    matched = 0
    y,x = np.mgrid[:192:2,:256:2]
    for t,*pose in poses[start:]:
        key = f'{root.name}_{t:.3f}'
        files = [root/folder/(key+suffix) for folder,suffix in [
            ('lowres_depth','.png'),('confidence','.png'),('lowres_wide_intrinsics','.pincam')]]
        if not all(f.is_file() for f in files):
            continue
        matched += 1
        if t-last < .24:
            continue
        w,h,fx,fy,cx,cy = np.loadtxt(files[2]).ravel()
        if (w,h)!=(256,192) or not np.isfinite([fx,fy,cx,cy]).all() or min(fx,fy)<=0:
            raise ValueError('invalid calibration')
        with Image.open(files[0]) as di, Image.open(files[1]) as ci:
            if di.mode not in ('I','I;16') or ci.mode!='L' or di.size!=ci.size or di.size!=(256,192):
                raise ValueError('invalid depth or confidence format')
            z = np.asarray(di)[::2,::2] / 1000.
            c = np.asarray(ci)[::2,::2]
        if c.max()>2:
            raise ValueError('confidence outside 0...2')
        ok = (z>=.25)&(z<=5)&(c>=1)
        if not ok.any():
            continue
        camera = np.stack(((x-cx)*z/fx,(y-cy)*z/fy,z),axis=-1)[ok]
        # World-to-camera Rodrigues + translation, inverted for row vectors.
        R = Rotation.from_rotvec(pose[:3]).as_matrix()
        center = -np.asarray(pose[3:]) @ R
        xyz = camera @ R + center
        last = t
        yield t,center,np.column_stack((xyz,c[ok])).astype('<f4')
    print('poses',len(poses),'exact',matched,file=sys.stderr)

if __name__ == '__main__':
    import struct
    count = 0
    for t,center,points in frames(Path(sys.argv[1]), int(sys.argv[2]) if len(sys.argv)>2 else 0):
        sys.stdout.buffer.write(struct.pack('<d3fI',t,*center,len(points)))
        sys.stdout.buffer.write(points.tobytes())
        count += 1
        if len(sys.argv)>2 and count==12:
            break
    print('sampled',count,'unused_tail',count%12,file=sys.stderr)
    if count<12:
        raise SystemExit('no complete window')
