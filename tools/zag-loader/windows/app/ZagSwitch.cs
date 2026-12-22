using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Documents;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Media.Effects;
using System.Windows.Shapes;

namespace ZagLoader;

/// The zagstore.app installation page's switch (.zi-switch), identical to the macOS
/// ZagSwitchToggleStyle: 51×31 pill; off = SwitchTrack with a 1-px SwitchEdge; on = the
/// spectrum gradient (cyan → blue → magenta), crossfading over 350 ms ease; 27-px white
/// thumb travelling 20 px over 480 ms cubic-bezier(.16, 1, .3, 1); disabled = switch at
/// 50%; label 15.5 px semibold, 18 px before the switch. No motion when Windows client
/// area animation is off. Theme colours come from MainWindow.ApplyTheme.
internal sealed class ZagSwitch : ToggleButton
{
    private const double Travel = 20;
    private static readonly KeySpline ThumbCurve = new(0.16, 1, 0.3, 1);
    private static readonly KeySpline FillCurve = new(0.25, 0.1, 0.25, 1);
    private readonly TranslateTransform slide = new();
    private Border? fill, edge, track;

    /// Shows a configuration fixed by the selected file: full colour, not changeable.
    public bool Locked
    {
        get => !IsHitTestVisible;
        set { IsHitTestVisible = !value; Focusable = !value; }
    }

    public ZagSwitch()
    {
        Template = BuildTemplate();
        Cursor = System.Windows.Input.Cursors.Hand;
        FocusVisualStyle = null;
        Checked += (_, _) => Animate(true);
        Unchecked += (_, _) => Animate(false);
        IsEnabledChanged += (_, _) => { if (track is not null) track.Opacity = IsEnabled ? 1 : .5; };
    }

    public override void OnApplyTemplate()
    {
        base.OnApplyTemplate();
        fill = GetTemplateChild("Fill") as Border;
        edge = GetTemplateChild("Edge") as Border;
        track = GetTemplateChild("Track") as Border;
        if (GetTemplateChild("Thumb") is Ellipse thumb) thumb.RenderTransform = slide;
        if (track is not null) track.Opacity = IsEnabled ? 1 : .5;
        Animate(IsChecked == true, immediate: true);
    }

    private void Animate(bool on, bool immediate = false)
    {
        if (fill is null || edge is null) return;
        double x = on ? Travel : 0, fillTo = on ? 1 : 0, edgeTo = on ? 0 : 1;
        if (immediate || !SystemParameters.ClientAreaAnimation)
        {
            slide.BeginAnimation(TranslateTransform.XProperty, null); slide.X = x;
            fill.BeginAnimation(OpacityProperty, null); fill.Opacity = fillTo;
            edge.BeginAnimation(OpacityProperty, null); edge.Opacity = edgeTo;
            return;
        }
        static DoubleAnimationUsingKeyFrames To(double value, double ms, KeySpline curve) =>
            new() { KeyFrames = { new SplineDoubleKeyFrame(value, KeyTime.FromTimeSpan(TimeSpan.FromMilliseconds(ms)), curve) } };
        slide.BeginAnimation(TranslateTransform.XProperty, To(x, 480, ThumbCurve));
        fill.BeginAnimation(OpacityProperty, To(fillTo, 350, FillCurve));
        edge.BeginAnimation(OpacityProperty, To(edgeTo, 350, FillCurve));
    }

    private static ControlTemplate BuildTemplate()
    {
        var root = new FrameworkElementFactory(typeof(StackPanel));
        root.SetValue(StackPanel.OrientationProperty, Orientation.Horizontal);
        root.SetValue(BackgroundProperty, Brushes.Transparent);

        var label = new FrameworkElementFactory(typeof(ContentPresenter));
        label.SetValue(VerticalAlignmentProperty, VerticalAlignment.Center);
        label.SetValue(MarginProperty, new Thickness(0, 0, 18, 0));
        label.SetValue(TextElement.FontSizeProperty, 15.5);
        label.SetValue(TextElement.FontWeightProperty, FontWeights.SemiBold);
        label.SetResourceReference(TextElement.ForegroundProperty, "SwitchLabel");
        root.AppendChild(label);

        var host = new FrameworkElementFactory(typeof(Grid));
        host.SetValue(WidthProperty, 51.0);
        host.SetValue(HeightProperty, 31.0);
        host.SetValue(VerticalAlignmentProperty, VerticalAlignment.Center);

        // Track carries the disabled opacity; children are its layers.
        var track = new FrameworkElementFactory(typeof(Border), "Track");
        track.SetValue(Border.CornerRadiusProperty, new CornerRadius(15.5));
        track.SetResourceReference(Border.BackgroundProperty, "SwitchTrack");
        var layers = new FrameworkElementFactory(typeof(Grid));

        var edge = new FrameworkElementFactory(typeof(Border), "Edge");
        edge.SetValue(Border.CornerRadiusProperty, new CornerRadius(15.5));
        edge.SetValue(Border.BorderThicknessProperty, new Thickness(1));
        edge.SetResourceReference(Border.BorderBrushProperty, "SwitchEdge");
        layers.AppendChild(edge);

        var fill = new FrameworkElementFactory(typeof(Border), "Fill");
        fill.SetValue(Border.CornerRadiusProperty, new CornerRadius(15.5));
        fill.SetValue(OpacityProperty, 0.0);
        fill.SetValue(Border.BackgroundProperty, new LinearGradientBrush(new GradientStopCollection
        {
            new(Color.FromRgb(0x13, 0xD5, 0xED), 0), new(Color.FromRgb(0x47, 0x77, 0xF8), .5), new(Color.FromRgb(0xBC, 0x44, 0xE5), 1)
        }, new Point(0, .5), new Point(1, .5)));
        layers.AppendChild(fill);

        var thumb = new FrameworkElementFactory(typeof(Ellipse), "Thumb");
        thumb.SetValue(WidthProperty, 27.0);
        thumb.SetValue(HeightProperty, 27.0);
        thumb.SetValue(HorizontalAlignmentProperty, HorizontalAlignment.Left);
        thumb.SetValue(VerticalAlignmentProperty, VerticalAlignment.Center);
        thumb.SetValue(MarginProperty, new Thickness(2, 0, 0, 0));
        thumb.SetValue(Shape.FillProperty, Brushes.White);
        thumb.SetValue(Shape.StrokeProperty, new SolidColorBrush(Color.FromArgb(15, 10, 16, 40)));
        thumb.SetValue(Shape.StrokeThicknessProperty, .5);
        thumb.SetValue(EffectProperty, new DropShadowEffect
        {
            Color = Color.FromRgb(10, 16, 40), Opacity = .28, BlurRadius = 6, ShadowDepth = 2, Direction = 270
        });
        layers.AppendChild(thumb);
        track.AppendChild(layers);
        host.AppendChild(track);

        // Keyboard focus: 2-px ring, 3 px outside the track.
        var ring = new FrameworkElementFactory(typeof(Border), "Ring");
        ring.SetValue(Border.CornerRadiusProperty, new CornerRadius(20.5));
        ring.SetValue(Border.BorderThicknessProperty, new Thickness(2));
        ring.SetValue(MarginProperty, new Thickness(-5));
        ring.SetValue(VisibilityProperty, Visibility.Collapsed);
        ring.SetValue(IsHitTestVisibleProperty, false);
        ring.SetResourceReference(Border.BorderBrushProperty, "FocusRing");
        host.AppendChild(ring);
        root.AppendChild(host);

        var template = new ControlTemplate(typeof(ZagSwitch)) { VisualTree = root };
        var focused = new Trigger { Property = IsKeyboardFocusedProperty, Value = true };
        focused.Setters.Add(new Setter(VisibilityProperty, Visibility.Visible, "Ring"));
        template.Triggers.Add(focused);
        return template;
    }
}
