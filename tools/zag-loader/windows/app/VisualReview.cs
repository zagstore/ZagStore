// l10n-exempt-begin visual review fixture: sample content for screenshot review builds
#if VISUAL_REVIEW
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace ZagLoader;

public sealed partial class MainWindow
{
    // Capture only the fixture-owned content visual, never the screen or any
    // other application's pixels. Both sides use two pixels per logical unit.
    private async Task CaptureSheets(string directory,string theme,RefractionTile tile)
    {
        void Capture(string name, FrameworkElement visual, Rect? region = null)
        {
            visual.UpdateLayout();
            var area = region ?? new Rect(visual.RenderSize);
            var target = new RenderTargetBitmap((int)Math.Ceiling(area.Width*2),
                (int)Math.Ceiling(area.Height*2),192,192,PixelFormats.Pbgra32);
            var drawing = new DrawingVisual();
            using (var dc = drawing.RenderOpen())
                dc.DrawRectangle(new VisualBrush(visual) { ViewboxUnits = BrushMappingMode.Absolute,
                    Viewbox = area, Stretch = Stretch.None },null,new Rect(area.Size));
            target.Render(drawing);
            var encoder = new PngBitmapEncoder();
            encoder.Frames.Add(BitmapFrame.Create(target));
            using (var output = File.Create(Path.Combine(directory,name+theme+".png"))) encoder.Save(output);

            var reference = Path.Combine(AppContext.BaseDirectory,"Reference",name+theme+".png");
            if (!File.Exists(reference)) return;
            var mac = new BitmapImage(new Uri(reference));
            int width = mac.PixelWidth+target.PixelWidth+16, height = Math.Max(mac.PixelHeight,target.PixelHeight);
            var pair = new DrawingVisual();
            using (var dc = pair.RenderOpen())
            {
                dc.DrawImage(mac,new Rect(0,0,mac.PixelWidth,mac.PixelHeight));
                dc.DrawImage(target,new Rect(mac.PixelWidth+16,0,target.PixelWidth,target.PixelHeight));
            }
            var result = new RenderTargetBitmap(width,height,96,96,PixelFormats.Pbgra32);
            result.Render(pair);
            var png = new PngBitmapEncoder();
            png.Frames.Add(BitmapFrame.Create(result));
            using var both = File.Create(Path.Combine(directory,"Compare-"+name+theme+".png"));
            png.Save(both);
        }

        async Task Sheet(string name, FormDialog dialog)
        {
            Console.Error.WriteLine($"Opening {name}");
            dialog.IsHitTestVisible = false;
            dialog.WindowStyle = WindowStyle.None;
            dialog.ShowActivated = false;
            dialog.Show();
            Console.Error.WriteLine($"Rendering {name}");
            try
            {
                await Task.Delay(300);
                Capture(name,(FrameworkElement)dialog.Content);
            }
            finally { dialog.Close(); }
            Console.Error.WriteLine($"Captured {name}");
        }

        Capture("",(FrameworkElement)Content);
        var languages = languageSelector.ContextMenu!;
        languages.IsOpen = true;
        try { await Task.Delay(300); Capture("Languages",languages); }
        finally { languages.IsOpen = false; }
        var menu = tile.ContextMenu!;
        menu.IsHitTestVisible = false;
        ShowMenu(menu,tile);
        try { await Task.Delay(220); Capture("DeviceMenu",menu); }
        finally { menu.IsOpen = false; }
        await Sheet("Verification",new VerificationDialog(this,T,
            "Apple verification options:\nc — Code\nr — Resend verification code\nd — Send to trusted Apple devices"));
        await Sheet("Pairing",new ReplyDialog(this,T,T("Enter the six-digit PIN shown on your Apple TV.") + "\nApple TV",true,true));
        await Sheet("Certificate",new ChoiceSheet(this,T,"Replace development certificate",
            "No matching signing key was found for this Apple ID’s existing development certificates. Choose a certificate to replace.",
            [("Zag Loader\nExpires 2027-12-14\nSerial ending 12345678","revoke:0")],true));
        await Sheet("Appearance",new SettingsDialog(this,T,language.Languages,"en",theme,"beta",false));
        await Sheet("Consent",new ConsentSheet(this,T));
        await Sheet("SignIn",new CredentialDialog(this,T,null,true,["sample@example.invalid"]));
        await Sheet("Inventory",new CertificatesDialog(this,T,
            [new CertificateRow("Zag Loader","12345678","fixture",new DateTimeOffset(2027,12,14,0,0,0,TimeSpan.Zero),true)],"sample@example.invalid","EXAMPLE123",true));
        try
        {
            progress.Visibility = Visibility.Visible;
            progressLabel.Text = "Installing 42%";
            progress.Value = 42;
            progress.IsIndeterminate = false;
            await Dispatcher.InvokeAsync(() => { }, System.Windows.Threading.DispatcherPriority.Render);
            await Task.Delay(600);
            // Crop the rendered window to the installation area.
            var root = (FrameworkElement)Content;
            var area = (FrameworkElement)((FrameworkElement)progress.Parent).Parent;
            root.UpdateLayout();
            var bounds = area.TransformToAncestor(root).TransformBounds(new Rect(area.RenderSize));
            bounds.Inflate(16,16);
            bounds.Intersect(new Rect(root.RenderSize));
            Capture("Progress",root,bounds);
        }
        finally { progress.Visibility = Visibility.Collapsed; }
    }
}
#endif
// l10n-exempt-end
