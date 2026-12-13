using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;

namespace InterviewAssistant.Infrastructure;

/// <summary>Small vector icons matching the SF Symbols used by the macOS app.</summary>
public sealed class MacStyleIcon : Control
{
    public static readonly DependencyProperty KindProperty = DependencyProperty.Register(
        nameof(Kind), typeof(string), typeof(MacStyleIcon),
        new FrameworkPropertyMetadata("sparkles", FrameworkPropertyMetadataOptions.AffectsRender));

    public string Kind
    {
        get => (string)GetValue(KindProperty);
        set => SetValue(KindProperty, value);
    }

    public MacStyleIcon()
    {
        Focusable = false;
        IsHitTestVisible = false;
        SnapsToDevicePixels = true;
    }

    protected override void OnRender(DrawingContext drawingContext)
    {
        base.OnRender(drawingContext);
        if (ActualWidth <= 0 || ActualHeight <= 0) return;
        var scale = Math.Min(ActualWidth, ActualHeight) / 24d;
        var offsetX = (ActualWidth - 24 * scale) / 2;
        var offsetY = (ActualHeight - 24 * scale) / 2;
        drawingContext.PushTransform(new TranslateTransform(offsetX, offsetY));
        drawingContext.PushTransform(new ScaleTransform(scale, scale));
        var brush = Foreground;
        var pen = new Pen(brush, 1.75) { StartLineCap = PenLineCap.Round, EndLineCap = PenLineCap.Round, LineJoin = PenLineJoin.Round };
        switch (Kind)
        {
            case "role": DrawRole(drawingContext, pen); break;
            case "company": DrawCompany(drawingContext, pen); break;
            case "library": DrawLibrary(drawingContext, pen); break;
            case "settings": DrawSettings(drawingContext, pen); break;
            case "director": DrawDirector(drawingContext, brush, pen); break;
            case "folder": DrawFolder(drawingContext, brush); break;
            case "clock": DrawClock(drawingContext, pen); break;
            case "sliders": DrawSliders(drawingContext, brush, pen); break;
            default: DrawSparkles(drawingContext, brush); break;
        }
        drawingContext.Pop();
        drawingContext.Pop();
    }

    private static void DrawSparkles(DrawingContext dc, Brush brush)
    {
        dc.DrawGeometry(brush, null, Geometry.Parse("M9,1 L11.15,7.1 L17,9.25 L11.15,11.4 L9,17.5 L6.85,11.4 L1,9.25 L6.85,7.1 Z"));
        dc.DrawGeometry(brush, null, Geometry.Parse("M18.5,12 L19.65,15.35 L23,16.5 L19.65,17.65 L18.5,21 L17.35,17.65 L14,16.5 L17.35,15.35 Z"));
        dc.DrawGeometry(brush, null, Geometry.Parse("M19,1 L19.7,3.3 L22,4 L19.7,4.7 L19,7 L18.3,4.7 L16,4 L18.3,3.3 Z"));
    }

    private static void DrawDirector(DrawingContext dc, Brush brush, Pen pen)
    {
        dc.DrawEllipse(brush, null, new Point(9, 6.1), 3.1, 3.1);
        dc.DrawGeometry(brush, null, Geometry.Parse("M3.6,20.5 C4.1,14.9 6.1,11.8 9,11.8 C11.9,11.8 13.9,14.9 14.4,20.5 Z"));
        dc.DrawGeometry(null, pen, Geometry.Parse("M15.2,7 C17.3,8.2 17.3,11.8 15.2,13 M18.2,4.5 C22.1,7 22.1,12.9 18.2,15.5"));
    }

    private static void DrawFolder(DrawingContext dc, Brush brush) =>
        dc.DrawGeometry(brush, null, Geometry.Parse("M2,5.2 C2,4 3,3 4.2,3 H9 L11.2,5.3 H19.8 C21,5.3 22,6.3 22,7.5 V18.5 C22,19.9 20.9,21 19.5,21 H4.5 C3.1,21 2,19.9 2,18.5 Z"));

    private static void DrawClock(DrawingContext dc, Pen pen)
    {
        dc.DrawEllipse(null, new Pen(pen.Brush, 2.2), new Point(12, 12), 9.2, 9.2);
        dc.DrawGeometry(null, new Pen(pen.Brush, 2.1) { StartLineCap = PenLineCap.Round, EndLineCap = PenLineCap.Round }, Geometry.Parse("M12,6.7 V12.2 L15.8,14.4"));
    }

    private static void DrawSliders(DrawingContext dc, Brush brush, Pen pen)
    {
        dc.DrawLine(pen, new Point(2, 6), new Point(22, 6));
        dc.DrawLine(pen, new Point(2, 12), new Point(22, 12));
        dc.DrawLine(pen, new Point(2, 18), new Point(22, 18));
        dc.DrawEllipse(brush, null, new Point(8, 6), 2.3, 2.3);
        dc.DrawEllipse(brush, null, new Point(16, 12), 2.3, 2.3);
        dc.DrawEllipse(brush, null, new Point(10.5, 18), 2.3, 2.3);
    }

    private static void DrawRole(DrawingContext dc, Pen pen)
    {
        dc.DrawGeometry(null, pen, Geometry.Parse("M4,9.85 C4,7.435 4,5.904 4.952,4.952 C5.904,4 7.435,4 9.85,4 H14.15 C16.565,4 18.096,4 19.048,4.952 C20,5.904 20,7.435 20,9.85 V14.15 C20,16.565 20,18.096 19.048,19.048 C18.096,20 16.565,20 14.15,20 H9.85 C7.435,20 5.904,20 4.952,19.048 C4,18.096 4,16.565 4,14.15 Z"));
        dc.DrawEllipse(null, pen, new Point(12, 10), 2.5, 2.5);
        dc.DrawGeometry(null, pen, Geometry.Parse("M6.418,19.8 A6,6 0 0 1 17.582,19.8"));
    }

    private static void DrawCompany(DrawingContext dc, Pen pen)
    {
        dc.DrawGeometry(null, pen, Geometry.Parse("M4,20 V6.5 A2.5,2.5 0 0 1 6.5,4 H9.5 A2.5,2.5 0 0 1 12,6.5 V20 M12,8 H17.5 A2.5,2.5 0 0 1 20,10.5 V20 M4,20 H20"));
        foreach (var point in new[]
        {
            new Point(8, 8), new Point(8, 12), new Point(8, 16),
            new Point(16, 12), new Point(16, 16)
        })
        {
            dc.DrawEllipse(pen.Brush, null, point, 1.12, 1.12);
        }
    }

    private static void DrawLibrary(DrawingContext dc, Pen pen)
    {
        dc.DrawGeometry(null, pen, Geometry.Parse("M4,5.8 C4,5.057 4,4.586 4.293,4.293 C4.586,4 5.057,4 5.8,4 H6.2 C6.943,4 7.414,4 7.707,4.293 C8,4.586 8,5.057 8,5.8 V20 H5.8 C5.057,20 4.586,20 4.293,19.707 C4,19.414 4,18.943 4,18.2 Z"));
        dc.DrawGeometry(null, pen, Geometry.Parse("M8,8 H10.2 C10.943,8 11.414,8 11.707,8.293 C12,8.586 12,9.057 12,9.8 V18.2 C12,18.943 12,19.414 11.707,19.707 C11.414,20 10.943,20 10.2,20 H8 Z"));
        dc.DrawGeometry(null, pen, Geometry.Parse("M15.624,18.073 C15.747,18.806 15.825,19.271 16.162,19.511 C16.499,19.752 16.964,19.674 17.697,19.552 L18.091,19.486 C18.824,19.363 19.289,19.285 19.529,18.948 C19.77,18.611 19.692,18.146 19.569,17.413 L18.018,8.142 C17.895,7.409 17.817,6.945 17.48,6.704 C17.143,6.463 16.678,6.541 15.945,6.664 L15.551,6.73 C14.818,6.852 14.353,6.93 14.113,7.267 C13.872,7.605 13.95,8.069 14.073,8.802 Z"));
    }

    private static void DrawSettings(DrawingContext dc, Pen pen)
    {
        dc.DrawGeometry(null, pen, Geometry.Parse("M9.479,5.914 C9.336,5.973 9.191,5.833 9.245,5.688 L9.898,3.942 C9.968,3.756 10.103,3.392 10.386,3.196 C10.669,3 11.057,3 11.255,3 H12.745 C12.943,3 13.331,3 13.614,3.196 C13.897,3.392 14.032,3.756 14.102,3.942 L14.755,5.688 C14.809,5.833 14.664,5.973 14.521,5.914 C14.378,5.855 14.374,5.653 14.515,5.589 L16.212,4.816 C16.393,4.733 16.745,4.572 17.084,4.634 C17.423,4.695 17.697,4.969 17.837,5.11 L18.89,6.163 C19.031,6.303 19.305,6.577 19.366,6.916 C19.428,7.255 19.267,7.607 19.184,7.788 L18.411,9.485 C18.347,9.626 18.145,9.622 18.086,9.479 C18.027,9.336 18.167,9.191 18.312,9.245 L20.058,9.898 C20.244,9.968 20.608,10.103 20.804,10.386 C21,10.669 21,11.057 21,11.255 V12.745 C21,12.943 21,13.331 20.804,13.614 C20.608,13.897 20.244,14.032 20.058,14.102 L18.312,14.755 C18.167,14.809 18.027,14.664 18.086,14.521 C18.145,14.378 18.347,14.374 18.411,14.515 L19.184,16.212 C19.267,16.393 19.428,16.745 19.366,17.084 C19.305,17.423 19.031,17.697 18.89,17.837 L17.837,18.89 C17.697,19.031 17.423,19.305 17.084,19.366 C16.745,19.428 16.393,19.267 16.212,19.184 L14.515,18.411 C14.374,18.347 14.378,18.145 14.521,18.086 C14.664,18.027 14.809,18.167 14.755,18.312 L14.102,20.058 C14.032,20.244 13.897,20.608 13.614,20.804 C13.331,21 12.943,21 12.745,21 H11.255 C11.057,21 10.669,21 10.386,20.804 C10.103,20.608 9.968,20.244 9.898,20.058 L9.245,18.312 C9.191,18.167 9.336,18.027 9.479,18.086 C9.622,18.145 9.626,18.347 9.485,18.411 L7.788,19.184 C7.607,19.267 7.255,19.428 6.916,19.366 C6.577,19.305 6.303,19.031 6.163,18.89 L5.11,17.837 C4.969,17.697 4.695,17.423 4.634,17.084 C4.572,16.745 4.733,16.393 4.816,16.212 L5.589,14.515 C5.653,14.374 5.855,14.378 5.914,14.521 C5.973,14.664 5.833,14.809 5.688,14.755 L3.942,14.102 C3.756,14.032 3.392,13.897 3.196,13.614 C3,13.331 3,12.943 3,12.745 V11.255 C3,11.057 3,10.669 3.196,10.386 C3.392,10.103 3.756,9.968 3.942,9.898 L5.688,9.245 C5.833,9.191 5.973,9.336 5.914,9.479 C5.855,9.622 5.653,9.626 5.589,9.485 L4.816,7.788 C4.733,7.607 4.572,7.255 4.634,6.916 C4.695,6.577 4.969,6.303 5.11,6.163 L6.163,5.11 C6.303,4.969 6.577,4.695 6.916,4.634 C7.255,4.572 7.607,4.733 7.788,4.816 L9.485,5.589 C9.626,5.653 9.622,5.855 9.479,5.914 Z"));
        dc.DrawEllipse(null, pen, new Point(12, 12), 2.625, 2.625);
    }
}
