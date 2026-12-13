using System.Windows.Controls;
using System.Windows;

namespace InterviewAssistant.Views;

public partial class ScheduleView : UserControl
{
    public ScheduleView() => InitializeComponent();

    private void More_Click(object sender, RoutedEventArgs e)
    {
        if (sender is Button { ContextMenu: { } menu } button)
        {
            menu.PlacementTarget = button;
            menu.IsOpen = true;
        }
    }
}
