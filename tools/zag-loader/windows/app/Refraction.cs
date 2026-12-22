using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Shapes;
using System.Xml.Linq;

namespace ZagLoader;

internal static class Refraction
{
    internal static Brush Paint(string key) => (Brush)Application.Current.FindResource(key);

    internal static Grid Atmosphere(bool dark,bool dialog = false)
    {
        var layer = new Grid();
        foreach (var bottom in new[] { false, true })
        {
            var point = bottom ? new Point(1,1) : new Point();
            var color = bottom ? Color.FromArgb((byte)(dark ? 31 : 15),255,43,214)
                               : Color.FromArgb((byte)(dark ? 46 : 23),41,121,255);
            if (dialog)
                color = bottom ? Color.FromArgb((byte)(dark ? 36 : 33),188,68,229)
                               : Color.FromArgb((byte)(dark ? 28 : 43),19,213,237);
            var radius = dialog ? bottom ? 300 : 330 : bottom ? 350 : 390;
            var end = color;
            end.A = 0;
            layer.Children.Add(new Border {
                Background = new RadialGradientBrush(color,end) { Center = point, GradientOrigin = point, RadiusX = 1, RadiusY = 1 },
                Width = radius, Height = radius, IsHitTestVisible = false,
                HorizontalAlignment = bottom ? HorizontalAlignment.Right : HorizontalAlignment.Left,
                VerticalAlignment = bottom ? VerticalAlignment.Bottom : VerticalAlignment.Top
            });
        }
        if (dialog)
        {
            var baseColor = dark ? Color.FromArgb(43,40,60,255) : Color.FromArgb(26,71,119,248);
            var fade = baseColor;
            fade.A = 0;
            layer.Children.Add(new Border { Width = 260, Height = 260, HorizontalAlignment = HorizontalAlignment.Left,
                VerticalAlignment = VerticalAlignment.Bottom, IsHitTestVisible = false,
                Background = new RadialGradientBrush(baseColor,fade) { Center = new Point(0,1), GradientOrigin = new Point(0,1),
                    RadiusX = 1, RadiusY = 1 } });
        }
        return layer;
    }

    internal static FrameworkElement Flag(string language)
    {
        if (language.Length <= 12 && language.All(c => char.IsAsciiLetter(c) || c == '-'))
        {
            var uri = new Uri("Flags/"+language.ToLowerInvariant()+".png",UriKind.Relative);
            try
            {
                using var resource = Application.GetResourceStream(uri)?.Stream;
                // ZAG_DYNAMIC_FLAG_FALLBACK_121: a new language need not have a bundled flag.
                if (resource is null) return Symbol("language",17,"Blue");
                var flag = System.Windows.Media.Imaging.BitmapFrame.Create(resource,
                    System.Windows.Media.Imaging.BitmapCreateOptions.None,System.Windows.Media.Imaging.BitmapCacheOption.OnLoad);
                return new Image { Source = flag, Width = 24, Height = 16, Stretch = Stretch.UniformToFill,
                    VerticalAlignment = VerticalAlignment.Center, SnapsToDevicePixels = true,
                    Clip = new RectangleGeometry(new Rect(0,0,24,16),3.5,3.5), Margin = new Thickness(0,0,6,0) };
            }
            catch (System.IO.IOException) { }
        }
        return Symbol("language",17,"Blue");
    }

    internal static FrameworkElement Symbol(string name, double size = 18, string color = "Muted")
    {
        // Dedicated vector marks: no private-use glyph or font substitution.
        if (name == "zagmark")
        {
            var drawing = new System.Windows.Shapes.Path { Data = Geometry.Parse("M5.1,6.6 L24.7,6.6 L5.1,23.4 L24.7,23.4"),
                Stroke = Paint(color), StrokeThickness = 2.7, StrokeStartLineCap = PenLineCap.Round,
                StrokeEndLineCap = PenLineCap.Round, StrokeLineJoin = PenLineJoin.Round };
            var zagMarkCanvas = new Canvas { Width = 30, Height = 30 }; zagMarkCanvas.Children.Add(drawing);
            return new Viewbox { Child = zagMarkCanvas, Width = size, Height = size, VerticalAlignment = VerticalAlignment.Center };
        }
        if (name == "applelogo")
        {
            // Monochrome Apple silhouette, with separate leaf.
            var path = new System.Windows.Shapes.Path { Data = Geometry.Parse("F1 M17.1,5.2 C17.7,4.3 18.1,3.1 18,2 C16.8,2.1 15.4,2.9 14.6,3.8 C13.8,4.6 13.2,5.8 13.3,6.9 C14.7,7 16.1,6.2 17.1,5.2 Z M21.2,17.1 C20.6,18.5 19.9,19.7 18.9,20.9 C17.9,22.2 16.9,23 15.5,23 C14.1,23 13.6,22.1 11.9,22.1 C10.2,22.1 9.7,23 8.3,23 C6.9,23 5.8,21.8 4.8,20.5 C1.9,16.5 1.7,11.9 3.4,9.3 C4.6,7.4 6.4,6.6 8.2,6.6 C9.8,6.6 10.8,7.5 12,7.5 C13.2,7.5 14.7,6.5 16.4,6.5 C18,6.5 19.5,7.3 20.5,8.6 C16.9,10.7 17.4,15.4 21.2,17.1 Z"),
                Fill = Paint(color), Stretch = Stretch.Uniform, Width = size, Height = size };
            return path;
        }
        if (name is "appletv" or "appletvpair")
        {
            var panel = new Canvas { Width = 32, Height = 28 };
            var body = new System.Windows.Shapes.Path { Data = Geometry.Parse("M6,3 H24 Q29,3 29,8 V19 Q29,24 24,24 H6 Q1,24 1,19 V8 Q1,3 6,3 Z"),
                Stroke = Paint(color), StrokeThickness = 1.7, StrokeLineJoin = PenLineJoin.Round };
            panel.Children.Add(body);
            var apple = Symbol("applelogo",11,color); Canvas.SetLeft(apple,5); Canvas.SetTop(apple,8); panel.Children.Add(apple);
            var letters = new System.Windows.Shapes.Path { Data = Geometry.Parse("M17,8 V16 Q17,19 20,18 M15,12 H20 M22,12 L24.6,18 L27,12"),
                Stroke = Paint(color), StrokeThickness = 1.65, StrokeStartLineCap = PenLineCap.Round,
                StrokeEndLineCap = PenLineCap.Round, StrokeLineJoin = PenLineJoin.Round };
            panel.Children.Add(letters);
            if (name == "appletvpair")
            {
                var badge = new System.Windows.Shapes.Ellipse { Width = 12, Height = 12, Fill = Paint(color), Stroke = Paint("Surface"), StrokeThickness = 1.2 };
                Canvas.SetLeft(badge,20); Canvas.SetTop(badge,16); panel.Children.Add(badge);
                var plus = new System.Windows.Shapes.Path { Data = Geometry.Parse("M23,22 H29 M26,19 V25"), Stroke = Paint("Surface"), StrokeThickness = 1.5,
                    StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round };
                panel.Children.Add(plus);
            }
            return new Viewbox { Child = panel, Width = size, Height = size, VerticalAlignment = VerticalAlignment.Center };
        }

        if (name is "discord" or "reddit" or "github")
        {
            using var source = Application.GetResourceStream(new Uri($"Marks/{name}.svg",UriKind.Relative)).Stream;
            var path = XDocument.Load(source).Descendants().First(x => x.Name.LocalName == "path");
            return new Path { Data = Geometry.Parse(path.Attribute("d")!.Value), Fill = Paint(color),
                Width = size, Height = size, Stretch = Stretch.Uniform };
        }
        // Draw the strokes in logical units. Private-use font glyphs can resolve
        // to empty squares on systems without Segoe Fluent Icons or MDL2.
        const string circle = "M12,2 A10,10 0 1 1 11.99,2 Z ";
        const string shield = "M12,2 L21,6 V12 Q21,18 12,22 Q3,18 3,12 V6 Z ";
        var strokes = name switch
        {
            "copy" => "M9,6 V2 H16 L22,8 V17 H18 M16,2 V8 H22 M3,7 H11 L16,12 V22 H3 Z M11,7 V12 H16",
            "lock" => shield+"M9,11 V9 A3,3 0 0 1 15,9 V11 M8,11 H16 V16 H8 Z",
            "refresh" => "M20,10 A8.1,8.1 0 1 0 19.6,16 M20,4 V10 H14",
            "gear" => "M12,8.5 A3.5,3.5 0 1 0 12.01,8.5 M12,2.5 V5.5 M12,18.5 V21.5 M2.5,12 H5.5 M18.5,12 H21.5 M5.3,5.3 L7.4,7.4 M16.6,16.6 L18.7,18.7 M5.3,18.7 L7.4,16.6 M16.6,7.4 L18.7,5.3",
            "zagmark" => "M4.08,5.28 H19.76 L4.08,18.72 H19.76",
            "tv" => "M5,3 H19 Q22,3 22,6 V18 Q22,21 19,21 H5 Q2,21 2,18 V6 Q2,3 5,3 Z M6,10 H11 M8.5,10 V15 M13,10 L15.5,15 18,10",
            // Apple TV hardware silhouette with a pairing badge, as on the macOS toolbar.
            "appletv" => "M5,6 H19 Q22,6 22,9 V16 Q22,19 19,19 H5 Q2,19 2,16 V9 Q2,6 5,6 Z M7,11 H10.5 M8.75,11 V15 M12.5,11 L14.5,15 16.5,11",
            "appletvpair" => "M3,5 H17 Q19,5 19,7 V12 M14,17 H3 Q1,17 1,15 V7 Q1,5 3,5 Z M6,9 H10 M8,9 V13 M11.5,9 L13,13 14.5,9 M19,13 A5,5 0 1 1 18.99,13 Z M16.5,18 H21.5 M19,15.5 V20.5",
            "eye" => "M1,12 Q12,1 23,12 Q12,23 1,12 Z M12,8.5 A3.5,3.5 0 1 1 11.99,8.5 Z",
            "shieldalert" => "M12,2 L20,5 V11 Q20,18 12,22 Q4,18 4,11 V5 Z M12,7 V13 M12,16.2 V16.6",
            "idcard" => "M4,5 H20 Q22,5 22,7 V17 Q22,19 20,19 H4 Q2,19 2,17 V7 Q2,5 4,5 Z M12,8 A2.5,2.5 0 1 1 11.99,8 Z M7,17 Q8,13 12,13 Q16,13 17,17",
            "warning" => "M12,3 L22,20 H2 Z M12,9 V14 M12,16.8 V17.2",
            // SF Symbol hand.raised, as on the macOS usage-statistics question.
            "hand" => "M8,12.5 V6 A1.4,1.4 0 0 1 10.8,6 V11 M10.8,10.5 V4 A1.4,1.4 0 0 1 13.6,4 V11 M13.6,10.5 V5 A1.4,1.4 0 0 1 16.4,5 V11.5 M16.4,11 V8 A1.4,1.4 0 0 1 19.2,8 V14.5 Q19.2,21.5 13,21.5 Q9.4,21.5 7.4,18.2 L4.8,13.8 A1.45,1.45 0 0 1 7.3,12.4 L8,13.4",
            "circle" => "M12,3 A9,9 0 1 1 11.99,3 Z",
            "checkcircle" => "M12,3 A9,9 0 1 1 11.99,3 Z M8,12.5 L11,15.5 16.5,9",
            "share" => "M12,3 V15 M8,7 L12,3 16,7 M8,10 H6 Q5,10 5,11 V20 Q5,21 6,21 H18 Q19,21 19,20 V11 Q19,10 18,10 H16",
            "person" => circle+"M12,6 A3.5,3.5 0 1 1 11.99,6 Z M5,19 Q6,14 12,14 Q18,14 19,19",
            "apps" => "M3,3 H10 V10 H3 Z M14,3 H21 V10 H14 Z M3,14 H10 V21 H3 Z M14,14 H21 V21 H14 Z",
            // SF Symbol list.bullet.rectangle, as used by the macOS App IDs command.
            "appids" => "M5,4 H19 Q22,4 22,7 V17 Q22,20 19,20 H5 Q2,20 2,17 V7 Q2,4 5,4 Z M6,9 H6.3 M9,9 H18 M6,12 H6.3 M9,12 H18 M6,15 H6.3 M9,15 H18",
            "pair" => "M8,9 L13,4 A5,5 0 0 1 20,11 L16,15 M16,15 L11,20 A5,5 0 0 1 4,13 L8,9 M9,15 L15,9",
            "certificate" or "stable" => shield+"M8,12 L11,15 16,9",
            "more" => "M4,12 H4.3 M12,12 H12.3 M20,12 H20.3",
            "plus" => circle+"M7,12 H17 M12,7 V17",
            "search" => "M10,2 A8,8 0 1 1 9.99,2 Z M16,16 L22,22",
            "settings" => "M2,7 H6 M12,7 H22 M2,17 H12 M18,17 H22 M9,4 A3,3 0 1 1 8.99,4 Z M15,14 A3,3 0 1 1 14.99,14 Z",
            "heart" => "M12,21 C-8,9 7,-3 12,7 C17,-3 32,9 12,21 Z",
            "language" => circle+"M2,12 H22 M4,7 H20 M4,17 H20 M12,2 C5,6 5,18 12,22 C19,18 19,6 12,2 Z",
            "usb" => "M9,7 H15 V15 H9 Z M10,4 V2 H14 V4 M12,15 V22",
            "wifi" => "M2,8 Q12,0 22,8 M5,12 Q12,6 19,12 M8,16 Q12,12 16,16 M12,19 V20",
            "box" => "M4,7 L13,2 22,7 13,12 Z M13,12 V22 L5,17 M22,7 V17 L13,22 M9,4.5 L18,9.5 M2,13 H9 M5,10 L2,13 5,16",
            "info" => circle+"M12,11 V17 M12,7 V7.2",
            "alert" => circle+"M12,7 V13 M12,17 V17.2",
            "next" => "M9,5 L16,12 9,19",
            "nightly" => "M10,3 A10,10 0 1 0 21,15 A9,9 0 0 1 10,3 M18,2 V8 M15,5 H21",
            "beta" => "M2,3 H10 M3.5,3 V18 A2.5,2.5 0 0 0 8.5,18 V3 M14,3 H22 M15.5,3 V18 A2.5,2.5 0 0 0 20.5,18 V3",
            _ => throw new ArgumentException(name)
        };
        var glyph = new Path { Data = Geometry.Parse(strokes), Stroke = Paint(color),
            Fill = name == "heart" ? Paint(color) : null, StrokeThickness = name == "more" ? 3 : name == "zagmark" ? 2.16 : name == "appletvpair" ? 1.45 : 1.8,
            StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round, StrokeLineJoin = PenLineJoin.Round };
        var canvas = new Canvas { Width = 24, Height = 24 };
        canvas.Children.Add(glyph);
        return new Viewbox { Child = canvas, Width = size, Height = size, VerticalAlignment = VerticalAlignment.Center };
    }

    internal static StackPanel Line(params UIElement[] items)
    {
        var panel = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        foreach (var item in items) panel.Children.Add(item);
        return panel;
    }

    internal static FrameworkElement Pulse(double size)
    {
        var group = new Grid { Width = (size+2)*1.8, Height = (size+2)*1.8 };
        var scale = new ScaleTransform();
        var halo = new Ellipse { Width = size+2, Height = size+2, Stroke = Paint("Live"),
            RenderTransformOrigin = new Point(.5,.5), RenderTransform = scale, Opacity = .45 };
        group.Children.Add(halo);
        group.Children.Add(new Ellipse { Width = size, Height = size, Fill = Paint("Live") });
        if (SystemParameters.ClientAreaAnimation)
        {
            DoubleAnimation Cycle(double from, double to) => new(from,to,TimeSpan.FromSeconds(1.4)) {
                EasingFunction = new QuadraticEase { EasingMode = EasingMode.EaseOut }, RepeatBehavior = RepeatBehavior.Forever };
            halo.BeginAnimation(UIElement.OpacityProperty,Cycle(.45,0));
            scale.BeginAnimation(ScaleTransform.ScaleXProperty,Cycle(1,1.8));
            scale.BeginAnimation(ScaleTransform.ScaleYProperty,Cycle(1,1.8));
        }
        return group;
    }
}

// WPF has no angular gradient brush. Rotate a cached colour wheel under a hollow
// rounded clip, keeping the tile's fill, layout and text completely stationary.
public sealed class SelectionRing : FrameworkElement
{
    static readonly DrawingImage Wheel = BuildWheel();
    static DrawingImage BuildWheel()
    {
        Color[] colors = [Color.FromRgb(0,219,255),Color.FromRgb(13,94,255),Color.FromRgb(107,46,255),
                          Color.FromRgb(242,41,227),Color.FromRgb(0,219,255)];
        var drawing = new DrawingGroup();
        Point Tip(double i) => new(Math.Cos(i*Math.PI/180),Math.Sin(i*Math.PI/180));
        using (var dc = drawing.Open())
        for (int i=0; i<360; ++i)
        {
            int slot = i/90;
            byte Mix(byte a, byte b) => (byte)(a+(b-a)*(i%90)/90.0);
            var a = colors[slot];
            var b = colors[slot+1];
            var segment = new StreamGeometry();
            using (var p = segment.Open())
            {
                p.BeginFigure(new Point(),true,true);
                p.LineTo(Tip(i),false,false);
                p.LineTo(Tip(i+1.6),false,false);
            }
            dc.DrawGeometry(new SolidColorBrush(Color.FromRgb(Mix(a.R,b.R),Mix(a.G,b.G),Mix(a.B,b.B))),null,segment);
        }
        var result = new DrawingImage(drawing);
        result.Freeze();
        return result;
    }

    protected override void OnRenderSizeChanged(SizeChangedInfo info)
    {
        base.OnRenderSizeChanged(info);
        var rect = new Rect(RenderSize);
        if (rect.Width < 5 || rect.Height < 5) return;
        var inner = rect;
        var stroke = TemplatedParent is RefractionTile { Account: true } ? 1.1 : 1.8;
        inner.Inflate(-stroke,-stroke);
        Clip = new CombinedGeometry(GeometryCombineMode.Exclude, new RectangleGeometry(rect,18,18),
            new RectangleGeometry(inner,18-stroke,18-stroke));
        var rotate = new RotateTransform(0,rect.Width/2,rect.Height/2);
        if (SystemParameters.ClientAreaAnimation)
            rotate.BeginAnimation(RotateTransform.AngleProperty,new DoubleAnimation(0,360,TimeSpan.FromSeconds(5))
                { RepeatBehavior = RepeatBehavior.Forever });
        var diameter = Math.Sqrt(rect.Width*rect.Width+rect.Height*rect.Height)+4;
        BackgroundWheel = new ImageBrush(Wheel) { Transform = rotate, TileMode = TileMode.None,
            ViewportUnits = BrushMappingMode.Absolute,
            Viewport = new Rect((rect.Width-diameter)/2,(rect.Height-diameter)/2,diameter,diameter) };
        InvalidateVisual();
    }
    ImageBrush? BackgroundWheel;
    protected override void OnRender(DrawingContext dc) => dc.DrawRectangle(BackgroundWheel,null,new Rect(RenderSize));
}
