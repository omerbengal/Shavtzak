import React from 'react';
import {AbsoluteFill, Easing, interpolate, spring, useCurrentFrame, useVideoConfig} from 'remotion';
import {Background} from '../components/Background';
import {Finger} from '../components/Finger';
import {Phone, PhonePose} from '../components/Phone';
import {Screens} from '../components/Screens';
import {loadRubik} from '../fonts';
import {theme} from '../theme';
import points from '../../public/self_attendance/points.json';

// Story: self check-in and the 👮🏻 marking list on "האירועים שלי"
// (V5.10.0, permanent members). No text, no sound.
// 1. The card of today's event: "סימון הגעה" and the 👮🏻 square.
// 2. Tap "סימון הגעה" -> the confirm -> "הגעתי" -> the green line.
// 3. Tap 👮🏻 -> the event's marking list -> tick another member.
// Screens: shavtzak/tool/story_capture/self_attendance_capture_test.dart (the
// real UserAssignmentsScreen with made-up people), coordinates from points.json.
export const SELF_ATTENDANCE_FRAMES = 400;

const clamp = {extrapolateLeft: 'clamp' as const, extrapolateRight: 'clamp' as const};
type Box = {x: number; y: number; left: number; top: number; width: number; height: number};
const P = points as Record<string, Box>;

// A pose that puts screen point (fx, fy) at the canvas centre.
const focus = (fx: number, fy: number, scale: number): PhonePose => ({
  x: 540 - (fx - 195) * scale,
  y: 960 - (fy - 422) * scale,
  scale,
});

// Frames.
const TAP_CHECKIN = 60; // 01 -> 02
const TAP_OK = 120; // 02 -> 03
const TAP_SQUARE = 200; // 03 -> 04
const TAP_ROW = 265; // 04 -> 05

// The Uri row's checkbox (the row's start, right side in RTL).
const ROW = {x: 358, y: P.row_uri.y + 10};

// Camera stops: [frame, fx, fy, scale].
const CAM: [number, number, number, number][] = [
  [0, 195, 300, 2.5],
  [TAP_CHECKIN + 4, 195, 300, 2.5],
  [TAP_CHECKIN + 24, 195, 420, 2.4],
  [TAP_OK + 4, 195, 420, 2.4],
  [TAP_OK + 24, 195, 290, 2.6],
  [TAP_SQUARE + 4, 195, 290, 2.6],
  [TAP_SQUARE + 24, 195, 260, 2.6],
  [340, 195, 260, 2.6],
  [380, 195, 400, 2.15],
];

export const SelfAttendance: React.FC = () => {
  loadRubik();
  const frame = useCurrentFrame();
  const {fps} = useVideoConfig();

  const rise = spring({frame, fps, config: {damping: 16}});
  const at = (i: number) =>
    interpolate(frame, CAM.map((c) => c[0]), CAM.map((c) => c[i]), {...clamp, easing: Easing.inOut(Easing.cubic)});
  const p = focus(at(1), at(2), at(3));
  const pose: PhonePose = {...p, y: p.y + (1 - rise) * 500, opacity: rise};

  const glow = (box: {left: number; top: number; width: number; height: number}, from: number, radius: number) => {
    const o = interpolate(frame, [from, from + 10, from + 45, from + 57], [0, 1, 1, 0], clamp);
    return o > 0 ? (
      <div
        style={{
          position: 'absolute',
          left: box.left - 4,
          top: box.top - 4,
          width: box.width + 8,
          height: box.height + 8,
          borderRadius: radius,
          border: `2px solid ${theme.success}`,
          boxShadow: `0 0 14px ${theme.success}`,
          opacity: o,
        }}
      />
    ) : null;
  };
  const square = P.square;
  const squareGlow = interpolate(frame, [TAP_OK + 40, TAP_OK + 50, TAP_SQUARE - 6, TAP_SQUARE], [0, 1, 1, 0], clamp);

  return (
    <AbsoluteFill style={{overflow: 'hidden'}}>
      <Background />
      <Phone pose={pose}>
        <Screens
          fade={8}
          steps={[
            {src: 'self_attendance/01_card.png', at: 0},
            {src: 'self_attendance/02_confirm.png', at: TAP_CHECKIN + 4},
            {src: 'self_attendance/03_arrived.png', at: TAP_OK + 4},
            {src: 'self_attendance/04_list.png', at: TAP_SQUARE + 4},
            {src: 'self_attendance/05_marked.png', at: TAP_ROW + 4},
          ]}
        />
        {frame >= TAP_OK + 4 && frame < TAP_SQUARE && glow(P.arrived, TAP_OK + 8, 12)}
        {squareGlow > 0 && (
          <div
            style={{
              position: 'absolute',
              left: square.left - 4,
              top: square.top - 4,
              width: square.width + 8,
              height: square.height + 8,
              borderRadius: 14,
              border: `2px solid ${theme.primary}`,
              boxShadow: `0 0 14px ${theme.primary}`,
              opacity: squareGlow,
            }}
          />
        )}
        {frame >= TAP_ROW + 4 && glow({left: 0, top: 224, width: 390, height: 74}, TAP_ROW + 8, 0)}
        <Finger
          show={[20, TAP_OK + 20]}
          path={[
            {f: 20, x: 220, y: 380},
            {f: TAP_CHECKIN - 6, x: P.checkin.x, y: P.checkin.y + 6},
            {f: TAP_CHECKIN + 30, x: P.checkin.x, y: P.checkin.y + 6},
            {f: TAP_OK - 6, x: P.confirm_ok.x, y: P.confirm_ok.y + 6},
            {f: TAP_OK + 20, x: P.confirm_ok.x, y: P.confirm_ok.y + 6},
          ]}
          taps={[TAP_CHECKIN, TAP_OK]}
        />
        <Finger
          show={[TAP_SQUARE - 40, TAP_ROW + 20]}
          path={[
            {f: TAP_SQUARE - 40, x: 250, y: 360},
            {f: TAP_SQUARE - 6, x: square.x, y: square.y + 6},
            {f: TAP_SQUARE + 24, x: square.x, y: square.y + 6},
            {f: TAP_ROW - 6, x: ROW.x, y: ROW.y},
            {f: TAP_ROW + 20, x: ROW.x, y: ROW.y},
          ]}
          taps={[TAP_SQUARE, TAP_ROW]}
        />
      </Phone>
    </AbsoluteFill>
  );
};
