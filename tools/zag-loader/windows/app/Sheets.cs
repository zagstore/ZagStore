using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Media.Effects;
using static ZagLoader.Refraction;

namespace ZagLoader;

internal static class Sheets
{
    // Transparent margin belongs to the shadow. Clip the whole content tree,
    // including the scroll viewport, in device-independent coordinates.
    internal static void Attach(Window window, FrameworkElement content)
    {
        const double radius = 28, inset = 18;
        window.WindowStyle = WindowStyle.None;
        window.AllowsTransparency = true;
        window.Background = Brushes.Transparent;
        window.UseLayoutRounding = true;
        window.Width += inset*2;
        var dark = ((SolidColorBrush)Paint("Dialog")).Color.R < 100;
        var surface = Atmosphere(dark,dialog:true);
        surface.Background = Paint("Dialog");
        surface.Children.Add(content);
        void ClipSurface() => surface.Clip = new RectangleGeometry(
            new Rect(0,0,surface.ActualWidth,surface.ActualHeight),radius-1,radius-1);
        surface.SizeChanged += (_,_) => ClipSurface();
        surface.Loaded += (_,_) => ClipSurface();
        var frame = new Border { Margin = new Thickness(inset), CornerRadius = new CornerRadius(radius),
            Background = Paint("Dialog"), BorderBrush = Paint("SheetBorder"), BorderThickness = new Thickness(1),
            Effect = new DropShadowEffect { BlurRadius = 16, ShadowDepth = 4, Direction = 270, Opacity = dark ? .55 : .23 },
            Child = surface };
        var host = new Grid { Background = Brushes.Transparent };
        host.Children.Add(frame);
        window.Content = host;
        surface.MouseLeftButtonDown += (_,e) =>
        {
            if (e.GetPosition(surface).Y < 42 && e.LeftButton == MouseButtonState.Pressed && !e.Handled)
                window.DragMove();
        };
        if (SystemParameters.ClientAreaAnimation)
        {
            var move = new TranslateTransform();
            frame.RenderTransform = move;
            window.Loaded += (_,_) =>
            {
                move.BeginAnimation(TranslateTransform.YProperty,new DoubleAnimation(6,0,TimeSpan.FromSeconds(.2))
                    { EasingFunction = new QuadraticEase { EasingMode = EasingMode.EaseOut } });
                host.BeginAnimation(UIElement.OpacityProperty,new DoubleAnimation(0,1,TimeSpan.FromSeconds(.18)));
            };
        }
    }

    internal static Button Languages(IEnumerable<string> tags,string selected,string label,Action<string> choose,bool title = false)
    {
        var picker = new RefractionButton { Height = 27, VerticalAlignment = VerticalAlignment.Center,
            ToolTip = label, Style = (Style)Application.Current.FindResource("LanguageButton") };
        AutomationProperties.SetName(picker,label);
        void Display(string tag)
        {
            var flag = Flag(tag);
            flag.Margin = new Thickness(0,0,5,0);
            var arrow = new System.Windows.Shapes.Path { Data = Geometry.Parse("M0,0 L3.5,3.5 7,0"),
                Width = 8, Height = 5, Stretch = Stretch.Uniform, Stroke = Paint("Tertiary"), StrokeThickness = 1.3, StrokeLineJoin = PenLineJoin.Round,
                VerticalAlignment = VerticalAlignment.Center };
            var line = Line(flag);
            if (title) line.Children.Add(new TextBlock { Text = Localisation.Name(tag), FontSize = 13,
                Margin = new Thickness(0,0,5,0), VerticalAlignment = VerticalAlignment.Center });
            line.Children.Add(arrow);
            picker.Content = line;
            AutomationProperties.SetHelpText(picker,Localisation.Name(tag));
        }
        Display(selected);
        var menu = new ContextMenu { Tag = label, PlacementTarget = picker, Placement = PlacementMode.Bottom,
            VerticalOffset = 5, Background = Brushes.Transparent,
            Style = (Style)Application.Current.FindResource("Languages") };
        foreach (var tag in tags.OrderBy(t => t == "en" ? 0 : t == "en-US" ? 1 : 2))
        {
            var flag = Flag(tag);
            flag.Margin = new Thickness(0,0,10,0);
            var row = new MenuItem { Header = Localisation.Name(tag), Icon = flag, IsChecked = tag == selected, Cursor = Cursors.Hand,
                Style = (Style)Application.Current.FindResource("LanguageRow") };
            row.Click += (_,_) =>
            {
                foreach (var item in menu.Items.OfType<MenuItem>()) item.IsChecked = item == row;
                Display(tag);
                choose(tag);
            };
            menu.Items.Add(row);
            if (tag == "en-US") menu.Items.Add(new Separator { Height = 1, Background = Paint("Edge"),
                Margin = new Thickness(8,3,8,3), IsHitTestVisible = false });
        }
        menu.Opened += (_,_) =>
        {
            picker.Background = Paint("Subtle");
            menu.Dispatcher.InvokeAsync(() =>
            {
                var current = menu.Items.OfType<MenuItem>().FirstOrDefault(i => i.IsChecked);
                if (!menu.IsOpen || current == null) return;
                current.Focus();
                if (menu.Template.FindName("Rows",menu) is ScrollViewer scroll)
                    scroll.ScrollToVerticalOffset(current.TranslatePoint(new Point(),scroll).Y + scroll.VerticalOffset
                        - (scroll.ViewportHeight-current.ActualHeight)/2);
            },System.Windows.Threading.DispatcherPriority.Loaded);
        };
        menu.Closed += (_,_) => picker.ClearValue(Control.BackgroundProperty);
        picker.ContextMenu = menu;
        picker.Click += (_,_) => menu.IsOpen = !menu.IsOpen;
        picker.PreviewKeyDown += (_,e) => { if (e.Key == Key.Down) { menu.IsOpen = true; e.Handled = true; } };
        return picker;
    }
}
