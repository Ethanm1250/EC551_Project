import cv2, numpy as np
W, H = 640, 400
S = 2                                   # work at 2x, then area-downsample (kills monitor moire)

def gray(n): return cv2.imread(f'photos/{n}.jpg', 0)

# --- photo 2 (LED off): corners measured by hand ---
src = np.float32([[60, 362], [138, 1798], [2192.5, 393], [2153.7, 1694]])
dst = np.float32([[0, 0], [0, 399], [600, 0], [600, 399]])
H_p2 = cv2.getPerspectiveTransform(src, dst)        # photo2 -> camera

def warp(img, Hc):
    Sm = np.diag([S, S, 1.0])
    big = cv2.warpPerspective(img, Sm @ Hc, (W * S, H * S), flags=cv2.INTER_AREA if False else cv2.INTER_LINEAR)
    return cv2.resize(big, (W, H), interpolation=cv2.INTER_AREA)

sift = cv2.SIFT_create(nfeatures=8000)
def match_to(ref_img, ref_H, n):
    """homography photo n -> camera, via SIFT matches against the rectified reference"""
    img = gray(n)
    # reference: rectified p2 at 2x for more detail
    Sm = np.diag([S, S, 1.0])
    ref_big = cv2.warpPerspective(ref_img, Sm @ ref_H, (W * S, H * S))
    cl = cv2.createCLAHE(3.0, (8, 8))
    k1, d1 = sift.detectAndCompute(cl.apply(img), None)
    k2, d2 = sift.detectAndCompute(cl.apply(ref_big), None)
    m = cv2.BFMatcher().knnMatch(d1, d2, k=2)
    good = [a for a, b in m if a.distance < 0.75 * b.distance]
    p1 = np.float32([k1[a.queryIdx].pt for a in good])
    p2 = np.float32([k2[a.trainIdx].pt for a in good]) / S
    Hm, inl = cv2.findHomography(p1, p2, cv2.RANSAC, 2.0)
    return Hm, len(good), int(inl.sum())

if __name__ == '__main__':
    p2 = gray('p2_off')
    out = {'p2_off': H_p2}
    for n in ['p1_off', 'p3_on', 'p4_on']:
        Hm, ng, ni = match_to(p2, H_p2, n)
        out[n] = Hm
        print(f'{n}: {ng} matches, {ni} inliers')
    np.save('homographies.npy', out, allow_pickle=True)
    for n, Hm in out.items():
        cam = warp(gray(n), Hm)
        cv2.imwrite(f'rect_{n}.png', cam)
        # where does the blue line (x=600) land? check in the colour photo
        im = cv2.imread(f'photos/{n}.jpg').astype(int)
        b, g, r = im[..., 0], im[..., 1], im[..., 2]
        ys, xs = np.nonzero((b > 150) & (b - r > 70) & (b - g > 20))
        if len(xs):
            pts = cv2.perspectiveTransform(np.float32(np.c_[xs, ys])[None], Hm)[0]
            k = (pts[:, 1] > 0) & (pts[:, 1] < 400) & (np.abs(pts[:, 0] - 600) < 20)
            print(f'  {n}: blue line maps to camera x = {np.median(pts[k, 0]):.1f} (should be 600), {k.sum()} px')
