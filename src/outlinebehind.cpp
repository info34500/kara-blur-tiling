/*
    Tiling Preview Under the Window.

    KWin puts its preview window (outline) in a layer above all normal
    windows: while dragging toward an edge, the preview covers the dragged
    window. This effect only changes the PAINTING ORDER: when the dragged
    window's turn comes, it paints the preview first (with the rest of the
    effect chain, so with the blur), then the window. When the preview's
    own turn comes later, it is skipped.

    Blur area: if the preview window declares a QML property "blurRect"
    (a rectangle, in window coordinates), the effect copies it on every frame
    into the dynamic property "kwin_blur" (of type KWin::RegionF, which QML
    cannot create). KWin's Blur effect then reads its area again. The preview
    can thus keep a fixed (full-screen) window and blur only the animated
    rectangle, without resizing the window on every frame.

    SPDX-License-Identifier: GPL-2.0-or-later
*/

#include <effect/effect.h>
#include <effect/effecthandler.h>
#include <effect/effectwindow.h>
#include <core/rect.h>
#include <core/region.h>

#include <QRectF>
#include <QWindow>

namespace KWin
{

class OutlineBehindEffect : public Effect
{
    Q_OBJECT

public:
    OutlineBehindEffect()
    {
        connect(effects, &EffectsHandler::windowAdded, this, &OutlineBehindEffect::slotWindowAdded);
        connect(effects, &EffectsHandler::windowClosed, this, &OutlineBehindEffect::slotWindowGone);
        connect(effects, &EffectsHandler::windowDeleted, this, &OutlineBehindEffect::slotWindowGone);
        for (EffectWindow *w : effects->stackingOrder()) {
            slotWindowAdded(w);
        }
    }

    static bool supported()
    {
        return effects->isOpenGLCompositing();
    }

    bool isActive() const override
    {
        return m_outline != nullptr;
    }

    int requestedEffectChainPosition() const override
    {
        // Early in the chain: the following effects (and the blur, in
        // drawWindow) still apply to the preview and to the window.
        return 5;
    }

    void prePaintScreen(ScreenPrePaintData &data) override
    {
        syncBlurRegion();
        effects->prePaintScreen(data);
    }

    void prePaintWindow(RenderView *view, EffectWindow *w, WindowPrePaintData &data) override
    {
        // KWin does not paint what an opaque window hides: under the dragged
        // window, the screen then keeps the previous frame (with that window
        // at its old position). The preview, painted right below it, would
        // blur those leftovers: a ghost of the window would jitter around it.
        // So the window is declared non-opaque while the preview is shown,
        // and everything below it gets painted.
        if (m_outline && (w->isUserMove() || w == m_parent)) {
            data.setTranslucent();
        }
        effects->prePaintWindow(view, w, data);
    }

    bool paintScreen(const RenderTarget &renderTarget, const RenderViewport &viewport, int mask, const Region &deviceRegion, LogicalOutput *screen) override
    {
        // Each screen is painted separately: reset on every pass.
        m_paintedEarly = false;
        m_screenRegion = deviceRegion;
        return effects->paintScreen(renderTarget, viewport, mask, deviceRegion, screen);
    }

    bool paintWindow(const RenderTarget &renderTarget, const RenderViewport &viewport, EffectWindow *w, int mask, const Region &deviceRegion, WindowPaintData &data) override
    {
        if (!m_outline || m_outline->isDeleted()) {
            return effects->paintWindow(renderTarget, viewport, w, mask, deviceRegion, data);
        }

        if (w == m_outline) {
            if (m_paintedEarly) {
                return true; // already painted under the dragged window
            }
            return effects->paintWindow(renderTarget, viewport, w, mask, deviceRegion, data);
        }

        // "Parent" window: the one being dragged. It is remembered after the
        // drop: the preview stays below it while the application resizes
        // (the preview shows around it, never the wallpaper), then during
        // its fade-out.
        if (w->isUserMove()) {
            m_parent = w;
        }

        if (w == m_parent && !m_paintedEarly) {
            // 1) the preview, with the rest of the chain (blur included)
            WindowPaintData outlineData;
            outlineData.setOpacity(m_outline->opacity()); // follows the QML fade
            const int outlineMask = PAINT_WINDOW_TRANSLUCENT;
            const bool ok = effects->paintWindow(renderTarget, viewport, m_outline, outlineMask, m_screenRegion, outlineData);
            m_paintedEarly = ok;
        }

        // 2) the window itself, on top
        return effects->paintWindow(renderTarget, viewport, w, mask, deviceRegion, data);
    }

private:
    // Copies "blurRect" (QML) into "kwin_blur" (read by the Blur effect)
    void syncBlurRegion()
    {
        if (!m_outline || m_outline->isDeleted()) {
            return;
        }
        QWindow *internal = m_outline->internalWindow();
        if (!internal) {
            return;
        }
        const QVariant value = internal->property("blurRect");
        if (!value.isValid()) {
            return; // preview without blur
        }
        const QRectF rect = value.toRectF();
        if (m_blurSynced && rect == m_lastBlurRect) {
            return;
        }
        m_blurSynced = true;
        m_lastBlurRect = rect;
        if (rect.isEmpty()) {
            // An empty region would mean "the whole window": remove the
            // property instead (no blur)
            internal->setProperty("kwin_blur", QVariant());
        } else {
            internal->setProperty("kwin_blur", QVariant::fromValue(RegionF(RectF(rect))));
        }
    }

    void slotWindowAdded(EffectWindow *w)
    {
        // The QML draws the preview in an internal window of its own, marked
        // with the "outlinePreview" property (KWin's own preview window,
        // isOutline(), is destroyed every time it is hidden).
        const QWindow *internal = w->internalWindow();
        if (w->isOutline() || (internal && internal->property("outlinePreview").toBool())) {
            m_outline = w;
            m_blurSynced = false; // the blur area is sent again on the next frame
        }
    }

    void slotWindowGone(EffectWindow *w)
    {
        if (w == m_outline) {
            // The preview may be recreated (zone change, drop): keep the
            // parent window, otherwise the new preview would be painted over
            // the window that was just dropped.
            m_outline = nullptr;
            m_paintedEarly = false;
        }
        if (w == m_parent) {
            m_parent = nullptr;
        }
    }

    EffectWindow *m_outline = nullptr;
    bool m_blurSynced = false;
    QRectF m_lastBlurRect;
    EffectWindow *m_parent = nullptr;
    bool m_paintedEarly = false;
    Region m_screenRegion;
};

KWIN_EFFECT_FACTORY_SUPPORTED(OutlineBehindEffect, "metadata.json", return OutlineBehindEffect::supported();)

} // namespace KWin

#include "outlinebehind.moc"
